package store

import (
	"context"
	"sort"
	"sync"
	"time"

	"github.com/google/uuid"
)

// MemoryStore is a thread-safe in-memory implementation of Store used for fast unit/integration tests.
type MemoryStore struct {
	mu         sync.RWMutex
	users      map[uuid.UUID]User
	usersEmail map[string]uuid.UUID
	devices    map[uuid.UUID]Device
	qrSessions map[uuid.UUID]QRAuthSession
	games      map[uuid.UUID]Game
	branches   map[uuid.UUID]Branch
	revisions  map[uuid.UUID]SaveRevision
}

func NewMemoryStore() *MemoryStore {
	return &MemoryStore{
		users:      make(map[uuid.UUID]User),
		usersEmail: make(map[string]uuid.UUID),
		devices:    make(map[uuid.UUID]Device),
		qrSessions: make(map[uuid.UUID]QRAuthSession),
		games:      make(map[uuid.UUID]Game),
		branches:   make(map[uuid.UUID]Branch),
		revisions:  make(map[uuid.UUID]SaveRevision),
	}
}

func (m *MemoryStore) CreateUser(_ context.Context, email, passwordHash string) (*User, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, exists := m.usersEmail[email]; exists {
		return nil, ErrAlreadyExists
	}
	u := User{ID: uuid.New(), Email: email, PasswordHash: passwordHash, CreatedAt: time.Now().UTC()}
	m.users[u.ID] = u
	m.usersEmail[email] = u.ID
	return &u, nil
}

func (m *MemoryStore) GetUserByEmail(_ context.Context, email string) (*User, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	id, ok := m.usersEmail[email]
	if !ok {
		return nil, ErrNotFound
	}
	u := m.users[id]
	return &u, nil
}

func (m *MemoryStore) GetUserByID(_ context.Context, id uuid.UUID) (*User, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	u, ok := m.users[id]
	if !ok {
		return nil, ErrNotFound
	}
	return &u, nil
}

func (m *MemoryStore) CreateDevice(_ context.Context, userID uuid.UUID, name, platform, refreshHash string) (*Device, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	now := time.Now().UTC()
	d := Device{
		ID:               uuid.New(),
		UserID:           userID,
		Name:             name,
		Platform:         platform,
		RefreshTokenHash: refreshHash,
		LastSeenAt:       now,
		CreatedAt:        now,
	}
	m.devices[d.ID] = d
	return &d, nil
}

func (m *MemoryStore) GetDeviceByID(_ context.Context, id uuid.UUID) (*Device, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	d, ok := m.devices[id]
	if !ok {
		return nil, ErrNotFound
	}
	return &d, nil
}

func (m *MemoryStore) UpdateDeviceRefresh(_ context.Context, deviceID uuid.UUID, refreshHash string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	d, ok := m.devices[deviceID]
	if !ok {
		return ErrNotFound
	}
	d.RefreshTokenHash = refreshHash
	d.LastSeenAt = time.Now().UTC()
	m.devices[deviceID] = d
	return nil
}

func (m *MemoryStore) ListDevicesByUser(_ context.Context, userID uuid.UUID) ([]Device, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	var out []Device
	for _, d := range m.devices {
		if d.UserID == userID {
			out = append(out, d)
		}
	}
	return out, nil
}

func (m *MemoryStore) CreateQRSession(_ context.Context, challengeHash, deviceName, platform string, expiresAt time.Time) (*QRAuthSession, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	sess := QRAuthSession{
		ID:            uuid.New(),
		ChallengeHash: challengeHash,
		DeviceName:    deviceName,
		Platform:      platform,
		Status:        "pending",
		ExpiresAt:     expiresAt,
		CreatedAt:     time.Now().UTC(),
	}
	m.qrSessions[sess.ID] = sess
	return &sess, nil
}

func (m *MemoryStore) GetQRSession(_ context.Context, id uuid.UUID) (*QRAuthSession, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	s, ok := m.qrSessions[id]
	if !ok {
		return nil, ErrNotFound
	}
	return &s, nil
}

func (m *MemoryStore) ApproveQRSession(_ context.Context, id uuid.UUID, challengeHash string, userID uuid.UUID, now time.Time) (*QRAuthSession, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	s, ok := m.qrSessions[id]
	if !ok {
		return nil, ErrNotFound
	}
	if s.Status != "pending" || s.ChallengeHash != challengeHash {
		return nil, ErrConflict
	}
	if now.After(s.ExpiresAt) {
		s.Status = "expired"
		m.qrSessions[id] = s
		return nil, ErrExpired
	}
	s.Status = "approved"
	s.ApprovedByUserID = &userID
	m.qrSessions[id] = s
	return &s, nil
}

func (m *MemoryStore) UpsertGame(_ context.Context, userID uuid.UUID, romSHA256, gameCode, title string) (*Game, *Branch, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var g Game
	found := false
	for _, existing := range m.games {
		if existing.UserID == userID && existing.RomSHA256 == romSHA256 {
			g = existing
			g.Title = title
			if gameCode != "" {
				g.GameCode = gameCode
			}
			m.games[g.ID] = g
			found = true
			break
		}
	}
	if !found {
		g = Game{
			ID:        uuid.New(),
			UserID:    userID,
			RomSHA256: romSHA256,
			GameCode:  gameCode,
			Title:     title,
			CreatedAt: time.Now().UTC(),
		}
		m.games[g.ID] = g
	}
	var mainBranch Branch
	branchFound := false
	for _, b := range m.branches {
		if b.GameID == g.ID && b.Name == "main" {
			mainBranch = b
			branchFound = true
			break
		}
	}
	if !branchFound {
		mainBranch = Branch{
			ID:        uuid.New(),
			GameID:    g.ID,
			Name:      "main",
			CreatedAt: time.Now().UTC(),
		}
		m.branches[mainBranch.ID] = mainBranch
	}
	return &g, &mainBranch, nil
}

func (m *MemoryStore) ListGames(_ context.Context, userID uuid.UUID) ([]Game, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := []Game{}
	for _, g := range m.games {
		if g.UserID == userID {
			out = append(out, g)
		}
	}
	return out, nil
}

func (m *MemoryStore) GetGameByHash(_ context.Context, userID uuid.UUID, romSHA256 string) (*Game, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	for _, g := range m.games {
		if g.UserID == userID && g.RomSHA256 == romSHA256 {
			copyG := g
			return &copyG, nil
		}
	}
	return nil, ErrNotFound
}

func (m *MemoryStore) ListBranches(_ context.Context, gameID uuid.UUID) ([]Branch, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := []Branch{}
	for _, b := range m.branches {
		if b.GameID == gameID {
			out = append(out, b)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].CreatedAt.Before(out[j].CreatedAt) })
	return out, nil
}

func (m *MemoryStore) GetBranch(_ context.Context, branchID uuid.UUID) (*Branch, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	b, ok := m.branches[branchID]
	if !ok {
		return nil, ErrNotFound
	}
	return &b, nil
}

func (m *MemoryStore) CreateBranch(_ context.Context, gameID uuid.UUID, name string, fromRevisionID *uuid.UUID) (*Branch, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, existing := range m.branches {
		if existing.GameID == gameID && existing.Name == name {
			return nil, ErrAlreadyExists
		}
	}
	b := Branch{
		ID:             uuid.New(),
		GameID:         gameID,
		Name:           name,
		HeadRevisionID: fromRevisionID,
		CreatedAt:      time.Now().UTC(),
	}
	m.branches[b.ID] = b
	return &b, nil
}

func (m *MemoryStore) ListRevisions(_ context.Context, branchID uuid.UUID) ([]SaveRevision, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := []SaveRevision{}
	for _, r := range m.revisions {
		if r.BranchID == branchID {
			out = append(out, r)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].CreatedAt.After(out[j].CreatedAt) })
	return out, nil
}

func (m *MemoryStore) GetRevision(_ context.Context, revisionID uuid.UUID) (*SaveRevision, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	r, ok := m.revisions[revisionID]
	if !ok {
		return nil, ErrNotFound
	}
	return &r, nil
}

func (m *MemoryStore) GetRevisionWithOwner(_ context.Context, revisionID uuid.UUID) (*SaveRevision, uuid.UUID, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	r, ok := m.revisions[revisionID]
	if !ok {
		return nil, uuid.Nil, ErrNotFound
	}
	b, ok := m.branches[r.BranchID]
	if !ok {
		return nil, uuid.Nil, ErrNotFound
	}
	g, ok := m.games[b.GameID]
	if !ok {
		return nil, uuid.Nil, ErrNotFound
	}
	return &r, g.UserID, nil
}

func (m *MemoryStore) CreateRevisionOptimistic(_ context.Context, rev SaveRevision, expectedHead *uuid.UUID) (*SaveRevision, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	b, ok := m.branches[rev.BranchID]
	if !ok {
		return nil, ErrNotFound
	}
	if !uuidPtrEqual(b.HeadRevisionID, expectedHead) {
		var remote *SaveRevision
		if b.HeadRevisionID != nil {
			if r, exists := m.revisions[*b.HeadRevisionID]; exists {
				copyR := r
				remote = &copyR
			}
		}
		return nil, &ConflictError{RemoteHead: remote}
	}
	if rev.ID == uuid.Nil {
		rev.ID = uuid.New()
	}
	rev.ParentRevisionID = b.HeadRevisionID
	rev.HasScreenshot = rev.ScreenshotBlobKey != ""
	rev.CreatedAt = time.Now().UTC()
	m.revisions[rev.ID] = rev
	headID := rev.ID
	b.HeadRevisionID = &headID
	m.branches[b.ID] = b
	return &rev, nil
}
