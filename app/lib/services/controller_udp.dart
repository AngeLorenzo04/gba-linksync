import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../emulator/gba_keys.dart';

/// Fixed 12-byte Big-Endian UDP controller packet (SRS §4.5):
/// [0..1] magic (0x4742 = "GB")
/// [2..5] session_token (uint32)
/// [6..9] seq_num (uint32, monotonic)
/// [10..11] buttons_mask (uint16)
class ControllerPacket {
  static const int magic = 0x4742;
  static const int byteLength = 12;

  final int sessionToken;
  final int seqNum;
  final int buttonsMask;

  const ControllerPacket({
    required this.sessionToken,
    required this.seqNum,
    required this.buttonsMask,
  });

  Uint8List encode() {
    final data = ByteData(byteLength);
    data.setUint16(0, magic, Endian.big);
    data.setUint32(2, sessionToken & 0xFFFFFFFF, Endian.big);
    data.setUint32(6, seqNum & 0xFFFFFFFF, Endian.big);
    data.setUint16(10, buttonsMask & 0xFFFF, Endian.big);
    return data.buffer.asUint8List();
  }

  static ControllerPacket? decode(Uint8List bytes) {
    if (bytes.length < byteLength) return null;
    final data = ByteData.sublistView(bytes);
    if (data.getUint16(0, Endian.big) != magic) return null;
    return ControllerPacket(
      sessionToken: data.getUint32(2, Endian.big),
      seqNum: data.getUint32(6, Endian.big),
      buttonsMask: data.getUint16(10, Endian.big),
    );
  }
}

/// Runs on Linux PC: listens on a local UDP port, filters by session token & monotonic seq_num,
/// and enforces a 200ms dead-man switch watchdog so inputs never get stuck if Wi-Fi drops.
class UdpControllerReceiver {
  final int expectedSessionToken;
  final Duration watchdogTimeout;
  void Function(int buttonsMask) onButtonsChanged;
  void Function()? onQuickSaveTriggered;
  void Function(bool connected)? onConnectionStateChanged;

  RawDatagramSocket? _socket;
  Timer? _watchdogTimer;
  int _lastSeq = 0;
  int _currentMask = 0;
  bool _connected = false;

  UdpControllerReceiver({
    required this.expectedSessionToken,
    required this.onButtonsChanged,
    this.onQuickSaveTriggered,
    this.onConnectionStateChanged,
    this.watchdogTimeout = const Duration(milliseconds: 200),
  });

  void setHandlers({
    required void Function(int buttonsMask) onButtonsChanged,
    void Function()? onQuickSaveTriggered,
    void Function(bool connected)? onConnectionStateChanged,
  }) {
    this.onButtonsChanged = onButtonsChanged;
    this.onQuickSaveTriggered = onQuickSaveTriggered;
    this.onConnectionStateChanged = onConnectionStateChanged;
    if (_connected) {
      this.onConnectionStateChanged?.call(true);
      if (_currentMask != 0) {
        this.onButtonsChanged(_currentMask);
      }
    }
  }

  int get port => _socket?.port ?? 0;
  int get currentMask => _currentMask;
  bool get isConnected => _connected;

  static int generateSessionToken() => Random.secure().nextInt(0x7FFFFFFF) + 1;

  Future<int> start({int bindPort = 0}) async {
    _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, bindPort);
    _socket!.listen((event) {
      if (event != RawSocketEvent.read) return;
      final datagram = _socket?.receive();
      if (datagram == null) return;
      handleIncomingBytes(datagram.data);
    });
    return _socket!.port;
  }

  /// Exposed for deterministic unit testing of packet validation and dead-man watchdog.
  void handleIncomingBytes(Uint8List raw) {
    final pkt = ControllerPacket.decode(raw);
    if (pkt == null) return;
    if (pkt.sessionToken != (expectedSessionToken & 0xFFFFFFFF)) return;
    if (pkt.seqNum <= _lastSeq) return;

    _lastSeq = pkt.seqNum;
    _resetWatchdog();

    if (!_connected) {
      _connected = true;
      onConnectionStateChanged?.call(true);
    }

    if ((pkt.buttonsMask & GbaKeys.quickSave) != 0 &&
        (_currentMask & GbaKeys.quickSave) == 0) {
      onQuickSaveTriggered?.call();
    }

    final cleanMask = pkt.buttonsMask & ~GbaKeys.heartbeat;
    if (cleanMask != _currentMask) {
      _currentMask = cleanMask;
      onButtonsChanged(_currentMask);
    }
  }

  void _resetWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = Timer(watchdogTimeout, () {
      if (_currentMask != 0) {
        _currentMask = 0;
        onButtonsChanged(0);
      }
      if (_connected) {
        _connected = false;
        onConnectionStateChanged?.call(false);
      }
    });
  }

  void stop() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _socket?.close();
    _socket = null;
    _currentMask = 0;
    _connected = false;
  }

  static Future<List<String>> discoverLocalLanIPv4() async {
    final preferred = <String>[];
    final fallback = <String>[];
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in ifaces) {
        final name = iface.name.toLowerCase();
        final isVirtual = name.startsWith('docker') ||
            name.startsWith('br-') ||
            name.startsWith('virbr') ||
            name.startsWith('veth') ||
            name.startsWith('lo');
        for (final addr in iface.addresses) {
          if (addr.isLoopback) continue;
          if (isVirtual) {
            fallback.add(addr.address);
          } else {
            preferred.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return [...preferred, ...fallback];
  }
}

/// Runs on Android phone in Controller Mode: sends button changes immediately + 50ms heartbeat.
class UdpControllerSender {
  final InternetAddress targetAddress;
  final int targetPort;
  final int sessionToken;

  RawDatagramSocket? _socket;
  Timer? _heartbeatTimer;
  int _seq = 0;
  int _currentMask = 0;

  UdpControllerSender({
    required this.targetAddress,
    required this.targetPort,
    required this.sessionToken,
  });

  Future<void> start() async {
    _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    _sendPacket(_currentMask | GbaKeys.heartbeat);
    _heartbeatTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      _sendPacket(_currentMask | GbaKeys.heartbeat);
    });
  }

  void updateButtons(int buttonsMask) {
    if (buttonsMask == _currentMask) return;
    _currentMask = buttonsMask;
    _sendPacket(_currentMask);
  }

  void pulseQuickSave() {
    _sendPacket(_currentMask | GbaKeys.quickSave);
    _sendPacket(_currentMask);
  }

  void _sendPacket(int mask) {
    final sock = _socket;
    if (sock == null) return;
    _seq += 1;
    final pkt = ControllerPacket(
      sessionToken: sessionToken,
      seqNum: _seq,
      buttonsMask: mask,
    );
    sock.send(pkt.encode(), targetAddress, targetPort);
  }

  void stop() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _currentMask = 0;
    _sendPacket(0);
    _socket?.close();
    _socket = null;
  }
}
