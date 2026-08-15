-- Enable necessary extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pg_partman";

-- 1. Parents (Dashboard Users)
CREATE TABLE parents (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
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
    pairing_code VARCHAR(10) UNIQUE, -- Used to link phone to parent account
    status VARCHAR(50) DEFAULT 'active', -- 'active', 'offline'
    last_heartbeat TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP
);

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
    p_type => 'native',
    p_interval=> '1 month',
    p_premake => 2
);