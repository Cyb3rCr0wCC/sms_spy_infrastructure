-- Enable necessary extensions and create the dedicated partman schema
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

CREATE SCHEMA IF NOT EXISTS partman;
CREATE EXTENSION IF NOT EXISTS pg_partman WITH SCHEMA partman;

-- 1. Parents (Dashboard Users)
CREATE TABLE parents (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name VARCHAR(255) NOT NULL,
    email VARCHAR(255) UNIQUE NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP
);

-- 2. Child Devices (The Android Forwarders)
CREATE TABLE child_devices (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    parent_id UUID NOT NULL REFERENCES parents(id) ON DELETE CASCADE,
    device_name VARCHAR(100) NOT NULL, -- e.g., "Sarah's Galaxy A54"
    device_token VARCHAR(255) UNIQUE, -- Used for push notifications
    pairing_code VARCHAR(10) UNIQUE, -- Used to link phone to parent account
    status VARCHAR(50) DEFAULT 'active', -- 'active', 'offline'
    last_heartbeat TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    is_blocked     BOOLEAN NOT NULL DEFAULT FALSE,
    blocked_until  TIMESTAMPTZ,
    blocked_reason TEXT,
);

CREATE INDEX idx_child_devices_token ON child_devices(device_token);

-- Index for fast lookups of a parent's devices
CREATE INDEX idx_child_devices_parent_id ON child_devices(parent_id);

-- 3. SMS Logs (Partitioned Firehose Table)
-- Stores every text message sent or received by the child's device
CREATE TABLE sms_logs (
    id UUID DEFAULT uuid_generate_v4(),
    child_device_id UUID NOT NULL, -- Omitted strict FK for maximum write speed
    direction VARCHAR(10) NOT NULL, -- 'inbound' (received) or 'outbound' (sent)
    contact_number VARCHAR(30) NOT NULL, -- The phone number of the other party
    contact_name VARCHAR(100), -- Resolved from the child's local address book if available
    message_body TEXT NOT NULL,
    received_at TIMESTAMPTZ NOT NULL, -- Timestamp when the SMS actually happened on the device
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP, -- Timestamp when it hit the database
    
    -- Composite Primary Key is mandatory for PostgreSQL range partitioning
    PRIMARY KEY (id, received_at)
) PARTITION BY RANGE (received_at);

-- B-Tree index to quickly fetch a specific device's chat history ordered by time
CREATE INDEX idx_sms_logs_device_time ON sms_logs(child_device_id, received_at DESC);

-- BRIN Index for massive space savings on time-series data
CREATE INDEX idx_sms_logs_received_at_brin ON sms_logs USING BRIN (received_at);

-- Configure pg_partman to automatically create monthly partitions for incoming text logs
SELECT partman.create_parent(
    p_parent_table => 'public.sms_logs',
    p_control => 'received_at',
    p_type => 'range',
    p_interval=> '1 month',
    p_premake => 2
);  


CREATE EXTENSION IF NOT EXISTS "postgis"; -- <--- ADD THIS LINE

CREATE TABLE location_history (
    id UUID DEFAULT uuid_generate_v4(),
    child_device_id UUID NOT NULL,
    coordinates GEOMETRY(Point, 4326) NOT NULL,
    speed FLOAT DEFAULT 0.0,
    battery_level INT DEFAULT 100,
    recorded_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (id, recorded_at)
) PARTITION BY RANGE (recorded_at);

CREATE INDEX idx_location_history_device_time ON location_history(child_device_id, recorded_at DESC);
CREATE INDEX idx_location_history_gis ON location_history USING GIST (coordinates);

SELECT partman.create_parent(
    p_parent_table => 'public.location_history',
    p_control => 'recorded_at',
    p_type => 'range',
    p_interval=> '1 month',
    p_premake => 2
);

CREATE TABLE IF NOT EXISTS revoked_tokens (
    jti UUID PRIMARY KEY,
    parent_id UUID NOT NULL REFERENCES parents(id) ON DELETE CASCADE,
    expires_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP
);

-- Index to optimize cleanup jobs and expiration queries
CREATE INDEX IF NOT EXISTS idx_revoked_tokens_expires_at ON revoked_tokens(expires_at);


CREATE TABLE stay_points (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    child_device_id UUID NOT NULL,
    coordinates GEOMETRY(Point, 4326) NOT NULL,
    arrival_time TIMESTAMPTZ NOT NULL,
    departure_time TIMESTAMPTZ NOT NULL,
    duration_seconds INT NOT NULL,
    ping_count INT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX idx_stay_points_device_time 
ON stay_points (child_device_id, arrival_time);



-- Device usage blocking & scheduling schema

-- Schedule table: when to block
CREATE TABLE IF NOT EXISTS device_schedules (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    child_device_id UUID NOT NULL REFERENCES child_devices(id) ON DELETE CASCADE,
    parent_id       UUID NOT NULL REFERENCES parents(id),
    name            TEXT NOT NULL,
    days_of_week    INT[] NOT NULL,
    start_time      TIME NOT NULL,
    end_time        TIME NOT NULL,
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_device_schedules_child_device_id
    ON device_schedules(child_device_id);


-- What apps are always allowed even during block
CREATE TABLE IF NOT EXISTS allowed_apps (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    child_device_id UUID NOT NULL REFERENCES child_devices(id) ON DELETE CASCADE,
    package_name    TEXT NOT NULL,
    app_name        TEXT NOT NULL,
    UNIQUE (child_device_id, package_name)
);

CREATE INDEX IF NOT EXISTS idx_allowed_apps_child_device_id
    ON allowed_apps(child_device_id);


CREATE TABLE installed_apps (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    child_device_id UUID NOT NULL REFERENCES child_devices(id) ON DELETE CASCADE,
    package_name VARCHAR(255) NOT NULL,   -- e.g. com.whatsapp
    app_name VARCHAR(255) NOT NULL,       -- label shown on the phone
    version_name VARCHAR(100),
    version_code BIGINT,
    is_system BOOLEAN NOT NULL DEFAULT FALSE,
    installed_at TIMESTAMPTZ,             -- firstInstallTime on the device
    updated_on_device_at TIMESTAMPTZ,     -- lastUpdateTime on the device
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_installed_apps_device_pkg UNIQUE (child_device_id, package_name)
);

CREATE INDEX idx_installed_apps_device_name ON installed_apps(child_device_id, app_name);