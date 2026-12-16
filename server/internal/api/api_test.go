package api

import (
	"bytes"
	"encoding/json"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gba-linksync/server/internal/store"
	"github.com/gorilla/websocket"
)

func newTestServer(t *testing.T) (*Server, *httptest.Server) {
	t.Helper()
	st := store.NewMemoryStore()
	blobs, err := store.NewLocalBlobStore(t.TempDir())
	if err != nil {
		t.Fatalf("blob store: %v", err)
	}
	srv := NewServer(st, blobs, "test-jwt-secret-32-bytes-minimum!", "http://localhost:8080")
	ts := httptest.NewServer(srv.Routes())
	t.Cleanup(ts.Close)
	return srv, ts
}

func postJSON(t *testing.T, url, token string, body any) *http.Response {
	t.Helper()
	raw, _ := json.Marshal(body)
	req, err := http.NewRequest(http.MethodPost, url, bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

func pushRevision(t *testing.T, url, token, expectedHead, note string, sav, screenshot []byte) *http.Response {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	if expectedHead != "" {
		_ = mw.WriteField("expected_head_revision_id", expectedHead)
	}
	if note != "" {
		_ = mw.WriteField("note", note)
	}
	fw, _ := mw.CreateFormFile("sav", "save.sav")
	_, _ = fw.Write(sav)
	if len(screenshot) > 0 {
		sw, _ := mw.CreateFormFile("screenshot", "thumb.png")
		_, _ = sw.Write(screenshot)
	}
	_ = mw.Close()

	req, err := http.NewRequest(http.MethodPost, url, &buf)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

func TestQRAuthFlowAndReplayProtection(t *testing.T) {
	_, ts := newTestServer(t)

	// 1. Register on Android phone
	regResp := postJSON(t, ts.URL+"/api/v1/auth/register", "", map[string]string{
		"email":       "player@example.com",
		"password":    "supersecret",
		"device_name": "Pixel 9",
		"platform":    "android",
	})
	if regResp.StatusCode != http.StatusCreated {
		t.Fatalf("register status = %d", regResp.StatusCode)
	}
	var regData struct {
		AccessToken string `json:"access_token"`
	}
	_ = json.NewDecoder(regResp.Body).Decode(&regData)

	// 2. Linux PC initializes QR session and opens WS listener
	initResp := postJSON(t, ts.URL+"/api/v1/auth/qr/init", "", map[string]string{
		"device_name": "Ubuntu Desktop",
		"platform":    "linux",
	})
	if initResp.StatusCode != http.StatusCreated {
		t.Fatalf("qr init status = %d", initResp.StatusCode)
	}
	var qrData struct {
		SessionID string `json:"session_id"`
		Challenge string `json:"challenge"`
	}
	_ = json.NewDecoder(initResp.Body).Decode(&qrData)

	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws/qr/" + qrData.SessionID
	wsConn, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("dial qr ws: %v", err)
	}
	defer wsConn.Close()

	// 3. Phone approves QR session
	approveResp := postJSON(t, ts.URL+"/api/v1/auth/qr/approve", regData.AccessToken, map[string]string{
		"session_id": qrData.SessionID,
		"challenge":  qrData.Challenge,
	})
	if approveResp.StatusCode != http.StatusOK {
		t.Fatalf("qr approve status = %d", approveResp.StatusCode)
	}

	// 4. PC receives tokens over WebSocket
	_ = wsConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	_, msgBytes, err := wsConn.ReadMessage()
	if err != nil {
		t.Fatalf("read qr ws: %v", err)
	}
	var wsPayload map[string]any
	_ = json.Unmarshal(msgBytes, &wsPayload)
	if wsPayload["type"] != "qr_approved" || wsPayload["access_token"] == "" {
		t.Fatalf("unexpected qr ws payload: %v", wsPayload)
	}

	// 5. Reusing the same QR challenge must fail with 409 Conflict
	replayResp := postJSON(t, ts.URL+"/api/v1/auth/qr/approve", regData.AccessToken, map[string]string{
		"session_id": qrData.SessionID,
		"challenge":  qrData.Challenge,
	})
	if replayResp.StatusCode != http.StatusConflict {
		t.Fatalf("expected 409 on QR replay, got %d", replayResp.StatusCode)
	}
}

func TestSyncBranchingAndOptimisticConflict(t *testing.T) {
	_, ts := newTestServer(t)

	regResp := postJSON(t, ts.URL+"/api/v1/auth/register", "", map[string]string{
		"email":    "sync@example.com",
		"password": "supersecret",
		"platform": "android",
	})
	var authRes struct {
		AccessToken string `json:"access_token"`
	}
	_ = json.NewDecoder(regResp.Body).Decode(&authRes)
	token := authRes.AccessToken

	romHash := strings.Repeat("a", 64)
	gameResp := postJSON(t, ts.URL+"/api/v1/games", token, map[string]string{
		"rom_sha256": romHash,
		"game_code":  "HMBW",
		"title":      "Homebrew Demo",
	})
	if gameResp.StatusCode != http.StatusOK {
		t.Fatalf("upsert game status = %d", gameResp.StatusCode)
	}
	var gameRes struct {
		MainBranch struct {
			ID string `json:"id"`
		} `json:"main_branch"`
	}
	_ = json.NewDecoder(gameResp.Body).Decode(&gameRes)
	mainBranchID := gameRes.MainBranch.ID

	revURL := ts.URL + "/api/v1/games/" + romHash + "/branches/" + mainBranchID + "/revisions"

	// Push rev1 (initial empty head)
	r1Resp := pushRevision(t, revURL, token, "", "Initial save", []byte("SAV_V1_DATA"), []byte("\x89PNG\r\n\x1a\nFAKE"))
	if r1Resp.StatusCode != http.StatusCreated {
		t.Fatalf("rev1 status = %d", r1Resp.StatusCode)
	}
	var r1 struct {
		Revision struct {
			ID string `json:"id"`
		} `json:"revision"`
	}
	_ = json.NewDecoder(r1Resp.Body).Decode(&r1)

	// Push rev2 (fast-forward on rev1)
	r2Resp := pushRevision(t, revURL, token, r1.Revision.ID, "After gym 1", []byte("SAV_V2_DATA"), nil)
	if r2Resp.StatusCode != http.StatusCreated {
		t.Fatalf("rev2 status = %d", r2Resp.StatusCode)
	}

	// Offline device tries to push on stale parent rev1 -> MUST return 409 Conflict with remote_head!
	conflictResp := pushRevision(t, revURL, token, r1.Revision.ID, "Offline branch", []byte("SAV_OFFLINE_DATA"), nil)
	if conflictResp.StatusCode != http.StatusConflict {
		t.Fatalf("expected 409 conflict, got %d", conflictResp.StatusCode)
	}
	var conflictBody struct {
		RemoteHead struct {
			ID   string `json:"id"`
			Note string `json:"note"`
		} `json:"remote_head"`
	}
	_ = json.NewDecoder(conflictResp.Body).Decode(&conflictBody)
	if conflictBody.RemoteHead.Note != "After gym 1" {
		t.Fatalf("expected remote_head note 'After gym 1', got %q", conflictBody.RemoteHead.Note)
	}

	// Create a new branch from rev1 ("Nuzlocke")
	branchResp := postJSON(t, ts.URL+"/api/v1/games/"+romHash+"/branches", token, map[string]any{
		"name":             "Nuzlocke",
		"from_revision_id": r1.Revision.ID,
	})
	if branchResp.StatusCode != http.StatusCreated {
		t.Fatalf("create branch status = %d", branchResp.StatusCode)
	}

	// Download rev1 .sav binary and verify content
	dlReq, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/v1/revisions/"+r1.Revision.ID+"/sav", nil)
	dlReq.Header.Set("Authorization", "Bearer "+token)
	dlResp, err := http.DefaultClient.Do(dlReq)
	if err != nil || dlResp.StatusCode != http.StatusOK {
		t.Fatalf("download sav failed: %v", err)
	}
	gotBytes, _ := io.ReadAll(dlResp.Body)
	if string(gotBytes) != "SAV_V1_DATA" {
		t.Fatalf("downloaded sav mismatch: %q", string(gotBytes))
	}
}

func TestPresenceAndHandoffWebSocket(t *testing.T) {
	_, ts := newTestServer(t)

	// Register phone
	phoneReg := postJSON(t, ts.URL+"/api/v1/auth/register", "", map[string]string{
		"email":    "handoff@example.com",
		"password": "supersecret",
		"platform": "android",
	})
	var phoneAuth struct {
		AccessToken string `json:"access_token"`
		Device      struct {
			ID string `json:"id"`
		} `json:"device"`
	}
	_ = json.NewDecoder(phoneReg.Body).Decode(&phoneAuth)

	// Login PC
	pcLogin := postJSON(t, ts.URL+"/api/v1/auth/login", "", map[string]string{
		"email":    "handoff@example.com",
		"password": "supersecret",
		"platform": "linux",
	})
	var pcAuth struct {
		AccessToken string `json:"access_token"`
	}
	_ = json.NewDecoder(pcLogin.Body).Decode(&pcAuth)

	wsBase := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws/presence?token="
	phoneWS, _, err := websocket.DefaultDialer.Dial(wsBase+phoneAuth.AccessToken, nil)
	if err != nil {
		t.Fatalf("dial phone presence: %v", err)
	}
	defer phoneWS.Close()
	// Consume initial snapshot
	_, _, _ = phoneWS.ReadMessage()

	// Phone announces active game
	_ = phoneWS.WriteJSON(map[string]any{
		"type":       "session_active",
		"rom_sha256": strings.Repeat("b", 64),
		"game_title": "Goodboy Homebrew",
		"branch_id":  "main",
	})
	time.Sleep(30 * time.Millisecond)

	// PC connects and receives snapshot showing Phone is actively playing
	pcWS, _, err := websocket.DefaultDialer.Dial(wsBase+pcAuth.AccessToken, nil)
	if err != nil {
		t.Fatalf("dial pc presence: %v", err)
	}
	defer pcWS.Close()

	_ = pcWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_, snapBytes, err := pcWS.ReadMessage()
	if err != nil {
		t.Fatalf("read pc snapshot: %v", err)
	}
	var snap struct {
		Type           string `json:"type"`
		ActiveSessions []struct {
			DeviceID  string `json:"device_id"`
			GameTitle string `json:"game_title"`
		} `json:"active_sessions"`
	}
	_ = json.Unmarshal(snapBytes, &snap)
	if len(snap.ActiveSessions) != 1 || snap.ActiveSessions[0].GameTitle != "Goodboy Homebrew" {
		t.Fatalf("unexpected presence snapshot: %s", string(snapBytes))
	}

	// PC triggers "Continua qui" handoff_request -> Phone receives it
	_ = pcWS.WriteJSON(map[string]any{
		"type":              "handoff_request",
		"target_device_id":  phoneAuth.Device.ID,
		"pc_lan_ips":        []string{"192.168.1.42"},
		"udp_port":          41234,
		"udp_session_token": 123456789,
	})
	_ = phoneWS.SetReadDeadline(time.Now().Add(2 * time.Second))
	_, handoffBytes, err := phoneWS.ReadMessage()
	if err != nil {
		t.Fatalf("phone did not receive handoff_request: %v", err)
	}
	var handoff map[string]any
	_ = json.Unmarshal(handoffBytes, &handoff)
	if handoff["type"] != "handoff_request" || int(handoff["udp_port"].(float64)) != 41234 {
		t.Fatalf("unexpected handoff payload: %v", handoff)
	}
}
