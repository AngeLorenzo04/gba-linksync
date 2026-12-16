CREATE TABLE IF NOT EXISTS users (
    id UUID PRIMARY KEY,
    email TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS devices (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    platform TEXT NOT NULL CHECK (platform IN ('linux', 'android', 'other')),
    refresh_token_hash TEXT NOT NULL,
    last_seen_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_devices_user_id ON devices(user_id);

CREATE TABLE IF NOT EXISTS qr_auth_sessions (
    id UUID PRIMARY KEY,
    challenge_hash TEXT NOT NULL,
    device_name TEXT NOT NULL,
    platform TEXT NOT NULL CHECK (platform IN ('linux', 'android', 'other')),
    status TEXT NOT NULL CHECK (status IN ('pending', 'approved', 'expired')),
    approved_by_user_id UUID REFERENCES users(id) ON DELETE CASCADE,
    expires_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS games (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    rom_sha256 TEXT NOT NULL,
    game_code TEXT NOT NULL DEFAULT '',
    title TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE(user_id, rom_sha256)
);

CREATE INDEX IF NOT EXISTS idx_games_user_id ON games(user_id);

CREATE TABLE IF NOT EXISTS branches (
    id UUID PRIMARY KEY,
    game_id UUID NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    head_revision_id UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE(game_id, name)
);

CREATE INDEX IF NOT EXISTS idx_branches_game_id ON branches(game_id);

CREATE TABLE IF NOT EXISTS save_revisions (
    id UUID PRIMARY KEY,
    branch_id UUID NOT NULL REFERENCES branches(id) ON DELETE CASCADE,
    parent_revision_id UUID REFERENCES save_revisions(id) ON DELETE SET NULL,
    device_id UUID REFERENCES devices(id) ON DELETE SET NULL,
    sav_sha256 TEXT NOT NULL,
    sav_size_bytes BIGINT NOT NULL,
    sav_blob_key TEXT NOT NULL,
    screenshot_blob_key TEXT NOT NULL DEFAULT '',
    playtime_delta_sec INT NOT NULL DEFAULT 0,
    note TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_revisions_branch_id ON save_revisions(branch_id, created_at DESC);
