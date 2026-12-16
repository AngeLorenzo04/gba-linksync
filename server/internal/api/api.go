package api

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gba-linksync/server/internal/auth"
	"github.com/gba-linksync/server/internal/hub"
	"github.com/gba-linksync/server/internal/store"
	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

const (
	accessTokenTTL  = 24 * time.Hour
	qrSessionTTL    = 120 * time.Second
	maxSavSizeBytes = 1024 * 1024     // 1 MB (GBA SRAM/Flash is <= 128 KB)
	maxImgSizeBytes = 2 * 1024 * 1024 // 2 MB screenshot cap
)

type Server struct {
	store           store.Store
	blobs           store.BlobStore
	auth            *auth.Manager
	hub             *hub.Hub
	publicServerURL string
	now             func() time.Time
	upgrader        websocket.Upgrader
}

func NewServer(st store.Store, blobs store.BlobStore, jwtSecret, publicServerURL string) *Server {
	return &Server{
		store:           st,
		blobs:           blobs,
		auth:            auth.NewManager(jwtSecret),
		hub:             hub.New(),
		publicServerURL: strings.TrimRight(publicServerURL, "/"),
		now:             func() time.Time { return time.Now().UTC() },
		upgrader: websocket.Upgrader{
			CheckOrigin: func(r *http.Request) bool { return true },
		},
	}
}

func (s *Server) Routes() http.Handler {
	mux := http.NewServeMux()

	mux.HandleFunc("GET /healthz", s.handleHealth)

	// Auth & QR Code Auth
	mux.HandleFunc("POST /api/v1/auth/register", s.handleRegister)
	mux.HandleFunc("POST /api/v1/auth/login", s.handleLogin)
	mux.HandleFunc("POST /api/v1/auth/refresh", s.handleRefresh)
	mux.HandleFunc("POST /api/v1/auth/qr/init", s.handleQRInit)
	mux.HandleFunc("GET /ws/qr/{session_id}", s.handleQRWebSocket)
	mux.HandleFunc("POST /api/v1/auth/qr/approve", s.requireAuth(s.handleQRApprove))

	// Devices & Presence/Handoff
	mux.HandleFunc("GET /api/v1/devices", s.requireAuth(s.handleListDevices))
	mux.HandleFunc("GET /ws/presence", s.handlePresenceWS)

	// Games, Branches & Save Revisions
	mux.HandleFunc("GET /api/v1/games", s.requireAuth(s.handleListGames))
	mux.HandleFunc("POST /api/v1/games", s.requireAuth(s.handleUpsertGame))
	mux.HandleFunc("GET /api/v1/games/{rom_sha256}/branches", s.requireAuth(s.handleListBranches))
	mux.HandleFunc("POST /api/v1/games/{rom_sha256}/branches", s.requireAuth(s.handleCreateBranch))
	mux.HandleFunc("GET /api/v1/games/{rom_sha256}/branches/{branch_id}/revisions", s.requireAuth(s.handleListRevisions))
	mux.HandleFunc("POST /api/v1/games/{rom_sha256}/branches/{branch_id}/revisions", s.requireAuth(s.handleCreateRevision))

	// Binary downloads (.sav + screenshot)
	mux.HandleFunc("GET /api/v1/revisions/{revision_id}/sav", s.requireAuth(s.handleDownloadSav))
	mux.HandleFunc("GET /api/v1/revisions/{revision_id}/screenshot", s.requireAuth(s.handleDownloadScreenshot))

	return withCORS(mux)
}

func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

type ctxKey string

const claimsCtxKey ctxKey = "claims"

func (s *Server) requireAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		raw := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if raw == "" || raw == r.Header.Get("Authorization") {
			writeError(w, http.StatusUnauthorized, "missing bearer token")
			return
		}
		claims, err := s.auth.ParseAccessToken(raw)
		if err != nil {
			writeError(w, http.StatusUnauthorized, "invalid token")
			return
		}
		ctx := context.WithValue(r.Context(), claimsCtxKey, claims)
		next(w, r.WithContext(ctx))
	}
}

func claimsFrom(r *http.Request) *auth.Claims {
	c, _ := r.Context().Value(claimsCtxKey).(*auth.Claims)
	return c
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func normalizePlatform(p string) string {
	switch strings.ToLower(strings.TrimSpace(p)) {
	case "linux":
		return "linux"
	case "android":
		return "android"
	default:
		return "other"
	}
}

func (s *Server) handleHealth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok", "service": "gba-linksync-server"})
}

type authRequest struct {
	Email      string `json:"email"`
	Password   string `json:"password"`
	DeviceName string `json:"device_name"`
	Platform   string `json:"platform"`
}

func (s *Server) issueSessionResponse(ctx context.Context, user *store.User, deviceName, platform string) (map[string]any, error) {
	refreshRaw, err := auth.RandomToken(32)
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(deviceName) == "" {
		deviceName = normalizePlatform(platform) + "-device"
	}
	dev, err := s.store.CreateDevice(ctx, user.ID, deviceName, normalizePlatform(platform), auth.SHA256Hex(refreshRaw))
	if err != nil {
		return nil, err
	}
	access, err := s.auth.IssueAccessToken(user.ID, dev.ID, dev.Platform, accessTokenTTL)
	if err != nil {
		return nil, err
	}
	return map[string]any{
		"access_token":  access,
		"refresh_token": refreshRaw,
		"user":          user,
		"device":        dev,
	}, nil
}

func (s *Server) handleRegister(w http.ResponseWriter, r *http.Request) {
	var req authRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	email := strings.ToLower(strings.TrimSpace(req.Email))
	if !strings.Contains(email, "@") || len(req.Password) < 6 {
		writeError(w, http.StatusBadRequest, "valid email and password (min 6 chars) required")
		return
	}
	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "failed to hash password")
		return
	}
	user, err := s.store.CreateUser(r.Context(), email, hash)
	if errors.Is(err, store.ErrAlreadyExists) {
		writeError(w, http.StatusConflict, "email already registered")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "create user failed")
		return
	}
	resp, err := s.issueSessionResponse(r.Context(), user, req.DeviceName, req.Platform)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "issue session failed")
		return
	}
	writeJSON(w, http.StatusCreated, resp)
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var req authRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	email := strings.ToLower(strings.TrimSpace(req.Email))
	user, err := s.store.GetUserByEmail(r.Context(), email)
	if err != nil || !auth.VerifyPassword(req.Password, user.PasswordHash) {
		writeError(w, http.StatusUnauthorized, "invalid credentials")
		return
	}
	resp, err := s.issueSessionResponse(r.Context(), user, req.DeviceName, req.Platform)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "issue session failed")
		return
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) handleRefresh(w http.ResponseWriter, r *http.Request) {
	var req struct {
		DeviceID     string `json:"device_id"`
		RefreshToken string `json:"refresh_token"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	devID, err := uuid.Parse(req.DeviceID)
	if err != nil || req.RefreshToken == "" {
		writeError(w, http.StatusBadRequest, "device_id and refresh_token required")
		return
	}
	dev, err := s.store.GetDeviceByID(r.Context(), devID)
	if err != nil || dev.RefreshTokenHash != auth.SHA256Hex(req.RefreshToken) {
		writeError(w, http.StatusUnauthorized, "invalid refresh token")
		return
	}
	newRefresh, err := auth.RandomToken(32)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "token generation failed")
		return
	}
	if err := s.store.UpdateDeviceRefresh(r.Context(), dev.ID, auth.SHA256Hex(newRefresh)); err != nil {
		writeError(w, http.StatusInternalServerError, "refresh update failed")
		return
	}
	access, err := s.auth.IssueAccessToken(dev.UserID, dev.ID, dev.Platform, accessTokenTTL)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "access token failed")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"access_token":  access,
		"refresh_token": newRefresh,
	})
}

func (s *Server) handleQRInit(w http.ResponseWriter, r *http.Request) {
	var req struct {
		DeviceName string `json:"device_name"`
		Platform   string `json:"platform"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	if strings.TrimSpace(req.DeviceName) == "" {
		req.DeviceName = "Linux Desktop"
	}
	challenge, err := auth.RandomToken(24)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "challenge error")
		return
	}
	expiresAt := s.now().Add(qrSessionTTL)
	sess, err := s.store.CreateQRSession(r.Context(), auth.SHA256Hex(challenge), req.DeviceName, normalizePlatform(req.Platform), expiresAt)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "qr session init failed")
		return
	}
	qrPayload, _ := json.Marshal(map[string]any{
		"v":   1,
		"t":   "qr_auth",
		"s":   sess.ID.String(),
		"c":   challenge,
		"srv": s.publicServerURL,
	})
	writeJSON(w, http.StatusCreated, map[string]any{
		"session_id": sess.ID.String(),
		"challenge":  challenge,
		"expires_at": expiresAt,
		"qr_payload": string(qrPayload),
	})
}

func (s *Server) handleQRWebSocket(w http.ResponseWriter, r *http.Request) {
	sessID, err := uuid.Parse(r.PathValue("session_id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid session_id")
		return
	}
	sess, err := s.store.GetQRSession(r.Context(), sessID)
	if err != nil {
		writeError(w, http.StatusNotFound, "session not found")
		return
	}
	if sess.Status != "pending" || s.now().After(sess.ExpiresAt) {
		writeError(w, http.StatusGone, "session no longer pending")
		return
	}

	conn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()

	ch := s.hub.RegisterQRWaiter(sessID)
	defer s.hub.UnregisterQRWaiter(sessID, ch)

	ttl := time.Until(sess.ExpiresAt)
	if ttl < time.Second {
		ttl = time.Second
	}
	timer := time.NewTimer(ttl)
	defer timer.Stop()

	select {
	case msg := <-ch:
		_ = conn.WriteMessage(websocket.TextMessage, msg)
	case <-timer.C:
		_ = conn.WriteJSON(map[string]string{"type": "qr_expired"})
	case <-r.Context().Done():
	}
}

func (s *Server) handleQRApprove(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	var req struct {
		SessionID string `json:"session_id"`
		Challenge string `json:"challenge"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	sessID, err := uuid.Parse(req.SessionID)
	if err != nil || req.Challenge == "" {
		writeError(w, http.StatusBadRequest, "session_id and challenge required")
		return
	}
	sess, err := s.store.ApproveQRSession(r.Context(), sessID, auth.SHA256Hex(req.Challenge), claims.UserID, s.now())
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "qr session not found")
		return
	}
	if errors.Is(err, store.ErrExpired) {
		writeError(w, http.StatusGone, "qr session expired")
		return
	}
	if errors.Is(err, store.ErrConflict) {
		writeError(w, http.StatusConflict, "qr session already used or invalid challenge")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "approve failed")
		return
	}

	user, err := s.store.GetUserByID(r.Context(), claims.UserID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "user lookup failed")
		return
	}
	sessionResp, err := s.issueSessionResponse(r.Context(), user, sess.DeviceName, sess.Platform)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "issue device session failed")
		return
	}
	sessionResp["type"] = "qr_approved"
	delivered := s.hub.NotifyQRApproved(sessID, sessionResp)

	writeJSON(w, http.StatusOK, map[string]any{
		"status":    "approved",
		"delivered": delivered,
		"device":    sessionResp["device"],
	})
}

func (s *Server) handleListDevices(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	devices, err := s.store.ListDevicesByUser(r.Context(), claims.UserID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "list devices failed")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"devices": devices})
}

func (s *Server) handlePresenceWS(w http.ResponseWriter, r *http.Request) {
	rawToken := r.URL.Query().Get("token")
	if rawToken == "" {
		rawToken = strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	}
	claims, err := s.auth.ParseAccessToken(rawToken)
	if err != nil {
		writeError(w, http.StatusUnauthorized, "invalid token")
		return
	}

	conn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()

	peer, activePeers := s.hub.RegisterPeer(claims.UserID, claims.DeviceID, claims.Platform)
	defer s.hub.UnregisterPeer(peer)

	go hub.WritePump(conn, peer)

	// Send initial active sessions snapshot to the newly connected device.
	if snapshot, err := json.Marshal(map[string]any{
		"type":            "presence_snapshot",
		"active_sessions": activePeers,
	}); err == nil {
		peer.Send <- snapshot
	}

	for {
		_, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		var msg map[string]any
		if err := json.Unmarshal(data, &msg); err != nil {
			continue
		}
		msgType, _ := msg["type"].(string)
		switch msgType {
		case "session_active":
			romHash, _ := msg["rom_sha256"].(string)
			title, _ := msg["game_title"].(string)
			branchID, _ := msg["branch_id"].(string)
			s.hub.SetSessionActive(peer, &hub.ActiveSession{
				DeviceID:  claims.DeviceID,
				Platform:  claims.Platform,
				RomSHA256: romHash,
				GameTitle: title,
				BranchID:  branchID,
			})
		case "session_idle":
			s.hub.SetSessionActive(peer, nil)
		case "handoff_request", "handoff_ready", "handoff_error":
			targetStr, _ := msg["target_device_id"].(string)
			targetID, err := uuid.Parse(targetStr)
			if err != nil {
				continue
			}
			msg["from_device_id"] = claims.DeviceID.String()
			msg["from_platform"] = claims.Platform
			s.hub.ForwardToDevice(claims.UserID, targetID, msg)
		}
	}
}

func (s *Server) handleListGames(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	games, err := s.store.ListGames(r.Context(), claims.UserID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "list games failed")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"games": games})
}

func (s *Server) handleUpsertGame(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	var req struct {
		RomSHA256 string `json:"rom_sha256"`
		GameCode  string `json:"game_code"`
		Title     string `json:"title"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	romHash := strings.ToLower(strings.TrimSpace(req.RomSHA256))
	if len(romHash) != 64 || strings.TrimSpace(req.Title) == "" {
		writeError(w, http.StatusBadRequest, "64-char rom_sha256 and title required")
		return
	}
	game, mainBranch, err := s.store.UpsertGame(r.Context(), claims.UserID, romHash, strings.TrimSpace(req.GameCode), strings.TrimSpace(req.Title))
	if err != nil {
		writeError(w, http.StatusInternalServerError, "upsert game failed")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"game":        game,
		"main_branch": mainBranch,
	})
}

func (s *Server) handleListBranches(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	game, err := s.store.GetGameByHash(r.Context(), claims.UserID, strings.ToLower(r.PathValue("rom_sha256")))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "game not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "game lookup failed")
		return
	}
	branches, err := s.store.ListBranches(r.Context(), game.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "list branches failed")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"branches": branches})
}

func (s *Server) handleCreateBranch(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	game, err := s.store.GetGameByHash(r.Context(), claims.UserID, strings.ToLower(r.PathValue("rom_sha256")))
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "game not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "game lookup failed")
		return
	}

	var req struct {
		Name           string  `json:"name"`
		FromRevisionID *string `json:"from_revision_id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	name := strings.TrimSpace(req.Name)
	if name == "" || len(name) > 64 {
		writeError(w, http.StatusBadRequest, "branch name required (max 64 chars)")
		return
	}
	var fromID *uuid.UUID
	if req.FromRevisionID != nil && strings.TrimSpace(*req.FromRevisionID) != "" {
		parsed, err := uuid.Parse(*req.FromRevisionID)
		if err != nil {
			writeError(w, http.StatusBadRequest, "invalid from_revision_id")
			return
		}
		_, ownerID, err := s.store.GetRevisionWithOwner(r.Context(), parsed)
		if err != nil || ownerID != claims.UserID {
			writeError(w, http.StatusNotFound, "source revision not found")
			return
		}
		fromID = &parsed
	}

	branch, err := s.store.CreateBranch(r.Context(), game.ID, name, fromID)
	if errors.Is(err, store.ErrAlreadyExists) {
		writeError(w, http.StatusConflict, "branch name already exists")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "create branch failed")
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"branch": branch})
}

func (s *Server) verifyBranchOwnership(ctx context.Context, userID uuid.UUID, romHash string, branchID uuid.UUID) (*store.Branch, error) {
	game, err := s.store.GetGameByHash(ctx, userID, strings.ToLower(romHash))
	if err != nil {
		return nil, err
	}
	branch, err := s.store.GetBranch(ctx, branchID)
	if err != nil {
		return nil, err
	}
	if branch.GameID != game.ID {
		return nil, store.ErrNotFound
	}
	return branch, nil
}

func (s *Server) handleListRevisions(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	branchID, err := uuid.Parse(r.PathValue("branch_id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid branch_id")
		return
	}
	if _, err := s.verifyBranchOwnership(r.Context(), claims.UserID, r.PathValue("rom_sha256"), branchID); err != nil {
		writeError(w, http.StatusNotFound, "branch not found")
		return
	}
	revs, err := s.store.ListRevisions(r.Context(), branchID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "list revisions failed")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"revisions": revs})
}

func (s *Server) handleCreateRevision(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	branchID, err := uuid.Parse(r.PathValue("branch_id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid branch_id")
		return
	}
	if _, err := s.verifyBranchOwnership(r.Context(), claims.UserID, r.PathValue("rom_sha256"), branchID); err != nil {
		writeError(w, http.StatusNotFound, "branch not found")
		return
	}

	if err := r.ParseMultipartForm(maxSavSizeBytes + maxImgSizeBytes + 64*1024); err != nil {
		writeError(w, http.StatusBadRequest, "multipart form required")
		return
	}

	savFile, _, err := r.FormFile("sav")
	if err != nil {
		writeError(w, http.StatusBadRequest, "sav file field required")
		return
	}
	defer savFile.Close()
	savBytes, err := io.ReadAll(io.LimitReader(savFile, maxSavSizeBytes+1))
	if err != nil || len(savBytes) == 0 || len(savBytes) > maxSavSizeBytes {
		writeError(w, http.StatusBadRequest, "sav must be between 1 byte and 1 MB")
		return
	}

	var expectedHead *uuid.UUID
	if rawExp := strings.TrimSpace(r.FormValue("expected_head_revision_id")); rawExp != "" {
		parsed, err := uuid.Parse(rawExp)
		if err != nil {
			writeError(w, http.StatusBadRequest, "invalid expected_head_revision_id")
			return
		}
		expectedHead = &parsed
	}

	playtimeDelta, _ := strconv.Atoi(r.FormValue("playtime_delta_sec"))
	note := strings.TrimSpace(r.FormValue("note"))

	revID := uuid.New()
	savSum := sha256.Sum256(savBytes)
	savHex := hex.EncodeToString(savSum[:])
	savKey := fmt.Sprintf("%s/%s.sav", claims.UserID.String(), revID.String())
	if err := s.blobs.Put(savKey, savBytes); err != nil {
		writeError(w, http.StatusInternalServerError, "store sav failed")
		return
	}

	screenshotKey := ""
	if imgFile, _, err := r.FormFile("screenshot"); err == nil {
		defer imgFile.Close()
		imgBytes, readErr := io.ReadAll(io.LimitReader(imgFile, maxImgSizeBytes+1))
		if readErr == nil && len(imgBytes) > 0 && len(imgBytes) <= maxImgSizeBytes {
			screenshotKey = fmt.Sprintf("%s/%s.img", claims.UserID.String(), revID.String())
			if err := s.blobs.Put(screenshotKey, imgBytes); err != nil {
				writeError(w, http.StatusInternalServerError, "store screenshot failed")
				return
			}
		}
	}

	devID := claims.DeviceID
	created, err := s.store.CreateRevisionOptimistic(r.Context(), store.SaveRevision{
		ID:                revID,
		BranchID:          branchID,
		DeviceID:          &devID,
		SavSHA256:         savHex,
		SavSizeBytes:      int64(len(savBytes)),
		SavBlobKey:        savKey,
		ScreenshotBlobKey: screenshotKey,
		PlaytimeDeltaSec:  playtimeDelta,
		Note:              note,
	}, expectedHead)
	if err != nil {
		var conflictErr *store.ConflictError
		if errors.As(err, &conflictErr) {
			writeJSON(w, http.StatusConflict, map[string]any{
				"error":       "revision conflict: remote branch head moved",
				"remote_head": conflictErr.RemoteHead,
			})
			return
		}
		writeError(w, http.StatusInternalServerError, "create revision failed")
		return
	}

	writeJSON(w, http.StatusCreated, map[string]any{"revision": created})
}

func (s *Server) handleDownloadSav(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	revID, err := uuid.Parse(r.PathValue("revision_id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid revision_id")
		return
	}
	rev, ownerID, err := s.store.GetRevisionWithOwner(r.Context(), revID)
	if err != nil || ownerID != claims.UserID {
		writeError(w, http.StatusNotFound, "revision not found")
		return
	}
	data, err := s.blobs.Get(rev.SavBlobKey)
	if err != nil {
		writeError(w, http.StatusNotFound, "sav blob missing")
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("X-Sav-SHA256", rev.SavSHA256)
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}

func (s *Server) handleDownloadScreenshot(w http.ResponseWriter, r *http.Request) {
	claims := claimsFrom(r)
	revID, err := uuid.Parse(r.PathValue("revision_id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid revision_id")
		return
	}
	rev, ownerID, err := s.store.GetRevisionWithOwner(r.Context(), revID)
	if err != nil || ownerID != claims.UserID || rev.ScreenshotBlobKey == "" {
		writeError(w, http.StatusNotFound, "screenshot not found")
		return
	}
	data, err := s.blobs.Get(rev.ScreenshotBlobKey)
	if err != nil {
		writeError(w, http.StatusNotFound, "screenshot blob missing")
		return
	}
	w.Header().Set("Content-Type", http.DetectContentType(data))
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}
