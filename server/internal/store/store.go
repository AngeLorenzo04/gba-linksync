package store

import (
	"context"
	_ "embed"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

//go:embed migrations.sql
var migrationsSQL string

var (
	ErrNotFound = errors.New("not found")
	ErrAlreadyExists = errors.New("already exists")
	ErrConflict = errors.New("revision conflict")
	ErrExpired  = errors.New("session expired")
)

type User struct {
	ID           uuid.UUID `json:"id"`
	Email        string    `json:"email"`
	PasswordHash string    `json:"-"`
	CreatedAt    time.Time `json:"created_at"`
}

type Device struct {
	ID               uuid.UUID `json:"id"`
	UserID           uuid.UUID `json:"user_id"`
	Name             string    `json:"name"`
	Platform         string    `json:"platform"`
	RefreshTokenHash string    `json:"-"`
	LastSeenAt       time.Time `json:"last_seen_at"`
	CreatedAt        time.Time `json:"created_at"`
}

type QRAuthSession struct {
	ID               uuid.UUID  `json:"id"`
	ChallengeHash    string     `json:"-"`
	DeviceName       string     `json:"device_name"`
	Platform         string     `json:"platform"`
	Status           string     `json:"status"`
	ApprovedByUserID *uuid.UUID `json:"approved_by_user_id,omitempty"`
	ExpiresAt        time.Time  `json:"expires_at"`
	CreatedAt        time.Time  `json:"created_at"`
}

type Game struct {
	ID        uuid.UUID `json:"id"`
	UserID    uuid.UUID `json:"user_id"`
	RomSHA256 string    `json:"rom_sha256"`
	GameCode  string    `json:"game_code"`
	Title     string    `json:"title"`
	CreatedAt time.Time `json:"created_at"`
}

type Branch struct {
	ID             uuid.UUID  `json:"id"`
	GameID         uuid.UUID  `json:"game_id"`
	Name           string     `json:"name"`
	HeadRevisionID *uuid.UUID `json:"head_revision_id"`
	CreatedAt      time.Time  `json:"created_at"`
}

type SaveRevision struct {
	ID                uuid.UUID  `json:"id"`
	BranchID          uuid.UUID  `json:"branch_id"`
	ParentRevisionID  *uuid.UUID `json:"parent_revision_id"`
	DeviceID          *uuid.UUID `json:"device_id"`
	SavSHA256         string     `json:"sav_sha256"`
	SavSizeBytes      int64      `json:"sav_size_bytes"`
	SavBlobKey        string     `json:"-"`
	ScreenshotBlobKey string     `json:"-"`
	HasScreenshot     bool       `json:"has_screenshot"`
	PlaytimeDeltaSec  int        `json:"playtime_delta_sec"`
	Note              string     `json:"note"`
	CreatedAt         time.Time  `json:"created_at"`
}

// ConflictError is returned when expected_head_revision_id does not match the remote branch head.
type ConflictError struct {
	RemoteHead *SaveRevision
}

func (e *ConflictError) Error() string {
	return ErrConflict.Error()
}

func (e *ConflictError) Unwrap() error {
	return ErrConflict
}

type Store interface {
	CreateUser(ctx context.Context, email, passwordHash string) (*User, error)
	GetUserByEmail(ctx context.Context, email string) (*User, error)
	GetUserByID(ctx context.Context, id uuid.UUID) (*User, error)

	CreateDevice(ctx context.Context, userID uuid.UUID, name, platform, refreshHash string) (*Device, error)
	GetDeviceByID(ctx context.Context, id uuid.UUID) (*Device, error)
	UpdateDeviceRefresh(ctx context.Context, deviceID uuid.UUID, refreshHash string) error
	ListDevicesByUser(ctx context.Context, userID uuid.UUID) ([]Device, error)

	CreateQRSession(ctx context.Context, challengeHash, deviceName, platform string, expiresAt time.Time) (*QRAuthSession, error)
	GetQRSession(ctx context.Context, id uuid.UUID) (*QRAuthSession, error)
	ApproveQRSession(ctx context.Context, id uuid.UUID, challengeHash string, userID uuid.UUID, now time.Time) (*QRAuthSession, error)

	UpsertGame(ctx context.Context, userID uuid.UUID, romSHA256, gameCode, title string) (*Game, *Branch, error)
	ListGames(ctx context.Context, userID uuid.UUID) ([]Game, error)
	GetGameByHash(ctx context.Context, userID uuid.UUID, romSHA256 string) (*Game, error)

	ListBranches(ctx context.Context, gameID uuid.UUID) ([]Branch, error)
	GetBranch(ctx context.Context, branchID uuid.UUID) (*Branch, error)
	CreateBranch(ctx context.Context, gameID uuid.UUID, name string, fromRevisionID *uuid.UUID) (*Branch, error)

	ListRevisions(ctx context.Context, branchID uuid.UUID) ([]SaveRevision, error)
	GetRevision(ctx context.Context, revisionID uuid.UUID) (*SaveRevision, error)
	GetRevisionWithOwner(ctx context.Context, revisionID uuid.UUID) (*SaveRevision, uuid.UUID, error)
	CreateRevisionOptimistic(ctx context.Context, rev SaveRevision, expectedHead *uuid.UUID) (*SaveRevision, error)
}

type PostgresStore struct {
	pool *pgxpool.Pool
}

func NewPostgresStore(ctx context.Context, databaseURL string) (*PostgresStore, error) {
	pool, err := pgxpool.New(ctx, databaseURL)
	if err != nil {
		return nil, fmt.Errorf("connect postgres: %w", err)
	}
	if err := pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, fmt.Errorf("ping postgres: %w", err)
	}
	if _, err := pool.Exec(ctx, migrationsSQL); err != nil {
		pool.Close()
		return nil, fmt.Errorf("apply migrations: %w", err)
	}
	return &PostgresStore{pool: pool}, nil
}

func (s *PostgresStore) Close() {
	s.pool.Close()
}

func isUniqueViolation(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && pgErr.Code == "23505"
}

func (s *PostgresStore) CreateUser(ctx context.Context, email, passwordHash string) (*User, error) {
	u := &User{ID: uuid.New(), Email: email, PasswordHash: passwordHash}
	err := s.pool.QueryRow(ctx,
		`INSERT INTO users (id, email, password_hash) VALUES ($1, $2, $3) RETURNING created_at`,
		u.ID, u.Email, u.PasswordHash,
	).Scan(&u.CreatedAt)
	if err != nil {
		if isUniqueViolation(err) {
			return nil, ErrAlreadyExists
		}
		return nil, err
	}
	return u, nil
}

func (s *PostgresStore) GetUserByEmail(ctx context.Context, email string) (*User, error) {
	u := &User{}
	err := s.pool.QueryRow(ctx,
		`SELECT id, email, password_hash, created_at FROM users WHERE email = $1`, email,
	).Scan(&u.ID, &u.Email, &u.PasswordHash, &u.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	return u, err
}

func (s *PostgresStore) GetUserByID(ctx context.Context, id uuid.UUID) (*User, error) {
	u := &User{}
	err := s.pool.QueryRow(ctx,
		`SELECT id, email, password_hash, created_at FROM users WHERE id = $1`, id,
	).Scan(&u.ID, &u.Email, &u.PasswordHash, &u.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	return u, err
}

func (s *PostgresStore) CreateDevice(ctx context.Context, userID uuid.UUID, name, platform, refreshHash string) (*Device, error) {
	d := &Device{
		ID:               uuid.New(),
		UserID:           userID,
		Name:             name,
		Platform:         platform,
		RefreshTokenHash: refreshHash,
	}
	err := s.pool.QueryRow(ctx,
		`INSERT INTO devices (id, user_id, name, platform, refresh_token_hash)
		 VALUES ($1, $2, $3, $4, $5) RETURNING last_seen_at, created_at`,
		d.ID, d.UserID, d.Name, d.Platform, d.RefreshTokenHash,
	).Scan(&d.LastSeenAt, &d.CreatedAt)
	return d, err
}

func (s *PostgresStore) GetDeviceByID(ctx context.Context, id uuid.UUID) (*Device, error) {
	d := &Device{}
	err := s.pool.QueryRow(ctx,
		`SELECT id, user_id, name, platform, refresh_token_hash, last_seen_at, created_at FROM devices WHERE id = $1`, id,
	).Scan(&d.ID, &d.UserID, &d.Name, &d.Platform, &d.RefreshTokenHash, &d.LastSeenAt, &d.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	return d, err
}

func (s *PostgresStore) UpdateDeviceRefresh(ctx context.Context, deviceID uuid.UUID, refreshHash string) error {
	ct, err := s.pool.Exec(ctx,
		`UPDATE devices SET refresh_token_hash = $2, last_seen_at = NOW() WHERE id = $1`,
		deviceID, refreshHash,
	)
	if err != nil {
		return err
	}
	if ct.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}

func (s *PostgresStore) ListDevicesByUser(ctx context.Context, userID uuid.UUID) ([]Device, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT id, user_id, name, platform, refresh_token_hash, last_seen_at, created_at
		 FROM devices WHERE user_id = $1 ORDER BY last_seen_at DESC`, userID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var devices []Device
	for rows.Next() {
		var d Device
		if err := rows.Scan(&d.ID, &d.UserID, &d.Name, &d.Platform, &d.RefreshTokenHash, &d.LastSeenAt, &d.CreatedAt); err != nil {
			return nil, err
		}
		devices = append(devices, d)
	}
	return devices, rows.Err()
}

func (s *PostgresStore) CreateQRSession(ctx context.Context, challengeHash, deviceName, platform string, expiresAt time.Time) (*QRAuthSession, error) {
	sess := &QRAuthSession{
		ID:            uuid.New(),
		ChallengeHash: challengeHash,
		DeviceName:    deviceName,
		Platform:      platform,
		Status:        "pending",
		ExpiresAt:     expiresAt,
	}
	err := s.pool.QueryRow(ctx,
		`INSERT INTO qr_auth_sessions (id, challenge_hash, device_name, platform, status, expires_at)
		 VALUES ($1, $2, $3, $4, 'pending', $5) RETURNING created_at`,
		sess.ID, sess.ChallengeHash, sess.DeviceName, sess.Platform, sess.ExpiresAt,
	).Scan(&sess.CreatedAt)
	return sess, err
}

func (s *PostgresStore) GetQRSession(ctx context.Context, id uuid.UUID) (*QRAuthSession, error) {
	sess := &QRAuthSession{}
	err := s.pool.QueryRow(ctx,
		`SELECT id, challenge_hash, device_name, platform, status, approved_by_user_id, expires_at, created_at
		 FROM qr_auth_sessions WHERE id = $1`, id,
	).Scan(&sess.ID, &sess.ChallengeHash, &sess.DeviceName, &sess.Platform, &sess.Status, &sess.ApprovedByUserID, &sess.ExpiresAt, &sess.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	return sess, err
}

func (s *PostgresStore) ApproveQRSession(ctx context.Context, id uuid.UUID, challengeHash string, userID uuid.UUID, now time.Time) (*QRAuthSession, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)

	sess := &QRAuthSession{}
	err = tx.QueryRow(ctx,
		`SELECT id, challenge_hash, device_name, platform, status, approved_by_user_id, expires_at, created_at
		 FROM qr_auth_sessions WHERE id = $1 FOR UPDATE`, id,
	).Scan(&sess.ID, &sess.ChallengeHash, &sess.DeviceName, &sess.Platform, &sess.Status, &sess.ApprovedByUserID, &sess.ExpiresAt, &sess.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if sess.Status != "pending" || sess.ChallengeHash != challengeHash {
		return nil, ErrConflict
	}
	if now.After(sess.ExpiresAt) {
		_, _ = tx.Exec(ctx, `UPDATE qr_auth_sessions SET status = 'expired' WHERE id = $1`, id)
		_ = tx.Commit(ctx)
		return nil, ErrExpired
	}

	_, err = tx.Exec(ctx,
		`UPDATE qr_auth_sessions SET status = 'approved', approved_by_user_id = $2 WHERE id = $1`,
		id, userID,
	)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	sess.Status = "approved"
	sess.ApprovedByUserID = &userID
	return sess, nil
}

func (s *PostgresStore) UpsertGame(ctx context.Context, userID uuid.UUID, romSHA256, gameCode, title string) (*Game, *Branch, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, nil, err
	}
	defer tx.Rollback(ctx)

	g := &Game{}
	err = tx.QueryRow(ctx,
		`INSERT INTO games (id, user_id, rom_sha256, game_code, title)
		 VALUES ($1, $2, $3, $4, $5)
		 ON CONFLICT (user_id, rom_sha256) DO UPDATE SET title = EXCLUDED.title, game_code = COALESCE(NULLIF(EXCLUDED.game_code, ''), games.game_code)
		 RETURNING id, user_id, rom_sha256, game_code, title, created_at`,
		uuid.New(), userID, romSHA256, gameCode, title,
	).Scan(&g.ID, &g.UserID, &g.RomSHA256, &g.GameCode, &g.Title, &g.CreatedAt)
	if err != nil {
		return nil, nil, err
	}

	b := &Branch{}
	err = tx.QueryRow(ctx,
		`INSERT INTO branches (id, game_id, name)
		 VALUES ($1, $2, 'main')
		 ON CONFLICT (game_id, name) DO UPDATE SET name = EXCLUDED.name
		 RETURNING id, game_id, name, head_revision_id, created_at`,
		uuid.New(), g.ID,
	).Scan(&b.ID, &b.GameID, &b.Name, &b.HeadRevisionID, &b.CreatedAt)
	if err != nil {
		return nil, nil, err
	}

	if err := tx.Commit(ctx); err != nil {
		return nil, nil, err
	}
	return g, b, nil
}

func (s *PostgresStore) ListGames(ctx context.Context, userID uuid.UUID) ([]Game, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT id, user_id, rom_sha256, game_code, title, created_at
		 FROM games WHERE user_id = $1 ORDER BY created_at DESC`, userID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	games := []Game{}
	for rows.Next() {
		var g Game
		if err := rows.Scan(&g.ID, &g.UserID, &g.RomSHA256, &g.GameCode, &g.Title, &g.CreatedAt); err != nil {
			return nil, err
		}
		games = append(games, g)
	}
	return games, rows.Err()
}

func (s *PostgresStore) GetGameByHash(ctx context.Context, userID uuid.UUID, romSHA256 string) (*Game, error) {
	g := &Game{}
	err := s.pool.QueryRow(ctx,
		`SELECT id, user_id, rom_sha256, game_code, title, created_at
		 FROM games WHERE user_id = $1 AND rom_sha256 = $2`, userID, romSHA256,
	).Scan(&g.ID, &g.UserID, &g.RomSHA256, &g.GameCode, &g.Title, &g.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	return g, err
}

func (s *PostgresStore) ListBranches(ctx context.Context, gameID uuid.UUID) ([]Branch, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT id, game_id, name, head_revision_id, created_at
		 FROM branches WHERE game_id = $1 ORDER BY created_at ASC`, gameID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	branches := []Branch{}
	for rows.Next() {
		var b Branch
		if err := rows.Scan(&b.ID, &b.GameID, &b.Name, &b.HeadRevisionID, &b.CreatedAt); err != nil {
			return nil, err
		}
		branches = append(branches, b)
	}
	return branches, rows.Err()
}

func (s *PostgresStore) GetBranch(ctx context.Context, branchID uuid.UUID) (*Branch, error) {
	b := &Branch{}
	err := s.pool.QueryRow(ctx,
		`SELECT id, game_id, name, head_revision_id, created_at FROM branches WHERE id = $1`, branchID,
	).Scan(&b.ID, &b.GameID, &b.Name, &b.HeadRevisionID, &b.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	return b, err
}

func (s *PostgresStore) CreateBranch(ctx context.Context, gameID uuid.UUID, name string, fromRevisionID *uuid.UUID) (*Branch, error) {
	b := &Branch{
		ID:             uuid.New(),
		GameID:         gameID,
		Name:           name,
		HeadRevisionID: fromRevisionID,
	}
	err := s.pool.QueryRow(ctx,
		`INSERT INTO branches (id, game_id, name, head_revision_id)
		 VALUES ($1, $2, $3, $4) RETURNING created_at`,
		b.ID, b.GameID, b.Name, b.HeadRevisionID,
	).Scan(&b.CreatedAt)
	if err != nil {
		if isUniqueViolation(err) {
			return nil, ErrAlreadyExists
		}
		return nil, err
	}
	return b, nil
}

func (s *PostgresStore) ListRevisions(ctx context.Context, branchID uuid.UUID) ([]SaveRevision, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT id, branch_id, parent_revision_id, device_id, sav_sha256, sav_size_bytes,
		        sav_blob_key, screenshot_blob_key, playtime_delta_sec, note, created_at
		 FROM save_revisions WHERE branch_id = $1 ORDER BY created_at DESC`, branchID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	revs := []SaveRevision{}
	for rows.Next() {
		var r SaveRevision
		if err := rows.Scan(
			&r.ID, &r.BranchID, &r.ParentRevisionID, &r.DeviceID, &r.SavSHA256, &r.SavSizeBytes,
			&r.SavBlobKey, &r.ScreenshotBlobKey, &r.PlaytimeDeltaSec, &r.Note, &r.CreatedAt,
		); err != nil {
			return nil, err
		}
		r.HasScreenshot = r.ScreenshotBlobKey != ""
		revs = append(revs, r)
	}
	return revs, rows.Err()
}

func (s *PostgresStore) GetRevision(ctx context.Context, revisionID uuid.UUID) (*SaveRevision, error) {
	r := &SaveRevision{}
	err := s.pool.QueryRow(ctx,
		`SELECT id, branch_id, parent_revision_id, device_id, sav_sha256, sav_size_bytes,
		        sav_blob_key, screenshot_blob_key, playtime_delta_sec, note, created_at
		 FROM save_revisions WHERE id = $1`, revisionID,
	).Scan(
		&r.ID, &r.BranchID, &r.ParentRevisionID, &r.DeviceID, &r.SavSHA256, &r.SavSizeBytes,
		&r.SavBlobKey, &r.ScreenshotBlobKey, &r.PlaytimeDeltaSec, &r.Note, &r.CreatedAt,
	)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	r.HasScreenshot = r.ScreenshotBlobKey != ""
	return r, nil
}

func (s *PostgresStore) GetRevisionWithOwner(ctx context.Context, revisionID uuid.UUID) (*SaveRevision, uuid.UUID, error) {
	r := &SaveRevision{}
	var ownerID uuid.UUID
	err := s.pool.QueryRow(ctx,
		`SELECT sr.id, sr.branch_id, sr.parent_revision_id, sr.device_id, sr.sav_sha256, sr.sav_size_bytes,
		        sr.sav_blob_key, sr.screenshot_blob_key, sr.playtime_delta_sec, sr.note, sr.created_at, g.user_id
		 FROM save_revisions sr
		 JOIN branches b ON b.id = sr.branch_id
		 JOIN games g ON g.id = b.game_id
		 WHERE sr.id = $1`, revisionID,
	).Scan(
		&r.ID, &r.BranchID, &r.ParentRevisionID, &r.DeviceID, &r.SavSHA256, &r.SavSizeBytes,
		&r.SavBlobKey, &r.ScreenshotBlobKey, &r.PlaytimeDeltaSec, &r.Note, &r.CreatedAt, &ownerID,
	)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, uuid.Nil, ErrNotFound
	}
	if err != nil {
		return nil, uuid.Nil, err
	}
	r.HasScreenshot = r.ScreenshotBlobKey != ""
	return r, ownerID, nil
}

func uuidPtrEqual(a, b *uuid.UUID) bool {
	if a == nil && b == nil {
		return true
	}
	if a == nil || b == nil {
		return false
	}
	return *a == *b
}

func (s *PostgresStore) CreateRevisionOptimistic(ctx context.Context, rev SaveRevision, expectedHead *uuid.UUID) (*SaveRevision, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)

	var currentHead *uuid.UUID
	err = tx.QueryRow(ctx, `SELECT head_revision_id FROM branches WHERE id = $1 FOR UPDATE`, rev.BranchID).Scan(&currentHead)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}

	if !uuidPtrEqual(currentHead, expectedHead) {
		var remoteRev *SaveRevision
		if currentHead != nil {
			r := &SaveRevision{}
			err = tx.QueryRow(ctx,
				`SELECT id, branch_id, parent_revision_id, device_id, sav_sha256, sav_size_bytes,
				        sav_blob_key, screenshot_blob_key, playtime_delta_sec, note, created_at
				 FROM save_revisions WHERE id = $1`, *currentHead,
			).Scan(
				&r.ID, &r.BranchID, &r.ParentRevisionID, &r.DeviceID, &r.SavSHA256, &r.SavSizeBytes,
				&r.SavBlobKey, &r.ScreenshotBlobKey, &r.PlaytimeDeltaSec, &r.Note, &r.CreatedAt,
			)
			if err == nil {
				r.HasScreenshot = r.ScreenshotBlobKey != ""
				remoteRev = r
			}
		}
		return nil, &ConflictError{RemoteHead: remoteRev}
	}

	if rev.ID == uuid.Nil {
		rev.ID = uuid.New()
	}
	rev.ParentRevisionID = currentHead
	err = tx.QueryRow(ctx,
		`INSERT INTO save_revisions
		 (id, branch_id, parent_revision_id, device_id, sav_sha256, sav_size_bytes,
		  sav_blob_key, screenshot_blob_key, playtime_delta_sec, note)
		 VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
		 RETURNING created_at`,
		rev.ID, rev.BranchID, rev.ParentRevisionID, rev.DeviceID, rev.SavSHA256, rev.SavSizeBytes,
		rev.SavBlobKey, rev.ScreenshotBlobKey, rev.PlaytimeDeltaSec, rev.Note,
	).Scan(&rev.CreatedAt)
	if err != nil {
		return nil, err
	}

	if _, err := tx.Exec(ctx, `UPDATE branches SET head_revision_id = $2 WHERE id = $1`, rev.BranchID, rev.ID); err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	rev.HasScreenshot = rev.ScreenshotBlobKey != ""
	return &rev, nil
}
