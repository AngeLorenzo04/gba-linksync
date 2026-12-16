package hub

import (
	"encoding/json"
	"sync"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

// ActiveSession describes what game/branch a device is currently playing.
type ActiveSession struct {
	DeviceID  uuid.UUID `json:"device_id"`
	Platform  string    `json:"platform"`
	RomSHA256 string    `json:"rom_sha256"`
	GameTitle string    `json:"game_title"`
	BranchID  string    `json:"branch_id"`
}

type Peer struct {
	UserID   uuid.UUID
	DeviceID uuid.UUID
	Platform string
	Send     chan []byte
	Active   *ActiveSession
}

type Hub struct {
	mu        sync.RWMutex
	qrWaiters map[uuid.UUID]chan []byte
	peers     map[uuid.UUID]map[uuid.UUID]*Peer
}

func New() *Hub {
	return &Hub{
		qrWaiters: make(map[uuid.UUID]chan []byte),
		peers:     make(map[uuid.UUID]map[uuid.UUID]*Peer),
	}
}

// RegisterQRWaiter registers a listener for a pending QR auth session.
func (h *Hub) RegisterQRWaiter(sessionID uuid.UUID) chan []byte {
	ch := make(chan []byte, 1)
	h.mu.Lock()
	h.qrWaiters[sessionID] = ch
	h.mu.Unlock()
	return ch
}

func (h *Hub) UnregisterQRWaiter(sessionID uuid.UUID, ch chan []byte) {
	h.mu.Lock()
	if cur, ok := h.qrWaiters[sessionID]; ok && cur == ch {
		delete(h.qrWaiters, sessionID)
	}
	h.mu.Unlock()
}

func (h *Hub) NotifyQRApproved(sessionID uuid.UUID, payload any) bool {
	data, err := json.Marshal(payload)
	if err != nil {
		return false
	}
	h.mu.RLock()
	ch, ok := h.qrWaiters[sessionID]
	h.mu.RUnlock()
	if !ok {
		return false
	}
	select {
	case ch <- data:
		return true
	default:
		return false
	}
}

func (h *Hub) RegisterPeer(userID, deviceID uuid.UUID, platform string) (*Peer, []ActiveSession) {
	peer := &Peer{
		UserID:   userID,
		DeviceID: deviceID,
		Platform: platform,
		Send:     make(chan []byte, 32),
	}
	h.mu.Lock()
	defer h.mu.Unlock()

	if h.peers[userID] == nil {
		h.peers[userID] = make(map[uuid.UUID]*Peer)
	}
	if old, exists := h.peers[userID][deviceID]; exists {
		close(old.Send)
	}
	h.peers[userID][deviceID] = peer

	var active []ActiveSession
	for id, other := range h.peers[userID] {
		if id != deviceID && other.Active != nil {
			active = append(active, *other.Active)
		}
	}
	return peer, active
}

func (h *Hub) UnregisterPeer(peer *Peer) {
	h.mu.Lock()
	var notifyIdle []byte
	if userPeers, ok := h.peers[peer.UserID]; ok {
		if cur, exists := userPeers[peer.DeviceID]; exists && cur == peer {
			if peer.Active != nil {
				notifyIdle, _ = json.Marshal(map[string]any{
					"type":      "session_idle",
					"device_id": peer.DeviceID.String(),
				})
			}
			delete(userPeers, peer.DeviceID)
			close(peer.Send)
			if len(userPeers) == 0 {
				delete(h.peers, peer.UserID)
			}
		}
	}
	var targets []*Peer
	if len(notifyIdle) > 0 {
		for _, other := range h.peers[peer.UserID] {
			targets = append(targets, other)
		}
	}
	h.mu.Unlock()

	for _, other := range targets {
		select {
		case other.Send <- notifyIdle:
		default:
		}
	}
}

func (h *Hub) SetSessionActive(peer *Peer, session *ActiveSession) {
	var msg []byte
	h.mu.Lock()
	peer.Active = session
	if session != nil {
		msg, _ = json.Marshal(map[string]any{
			"type":       "session_active",
			"device_id":  session.DeviceID.String(),
			"platform":   session.Platform,
			"rom_sha256": session.RomSHA256,
			"game_title": session.GameTitle,
			"branch_id":  session.BranchID,
		})
	} else {
		msg, _ = json.Marshal(map[string]any{
			"type":      "session_idle",
			"device_id": peer.DeviceID.String(),
		})
	}
	var targets []*Peer
	for id, other := range h.peers[peer.UserID] {
		if id != peer.DeviceID {
			targets = append(targets, other)
		}
	}
	h.mu.Unlock()

	for _, other := range targets {
		select {
		case other.Send <- msg:
		default:
		}
	}
}

// ForwardToDevice delivers a JSON message to another device belonging to the same user.
func (h *Hub) ForwardToDevice(userID, targetDeviceID uuid.UUID, payload map[string]any) bool {
	data, err := json.Marshal(payload)
	if err != nil {
		return false
	}
	h.mu.RLock()
	var target *Peer
	if userPeers, ok := h.peers[userID]; ok {
		target = userPeers[targetDeviceID]
	}
	h.mu.RUnlock()
	if target == nil {
		return false
	}
	select {
	case target.Send <- data:
		return true
	default:
		return false
	}
}

// WritePump drains a peer's outbound channel onto its WebSocket connection.
func WritePump(conn *websocket.Conn, peer *Peer) {
	for msg := range peer.Send {
		if err := conn.WriteMessage(websocket.TextMessage, msg); err != nil {
			return
		}
	}
}
