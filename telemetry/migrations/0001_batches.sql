CREATE TABLE batches (
  install_id TEXT NOT NULL CHECK (length(install_id) = 64 AND install_id NOT GLOB '*[^0-9a-f]*'),
  received_at INTEGER NOT NULL,
  schema_version INTEGER NOT NULL,
  app_version TEXT NOT NULL,
  os_version TEXT NOT NULL,
  hardware_model TEXT NOT NULL,
  events TEXT NOT NULL CHECK (json_valid(events))
) STRICT;

CREATE INDEX batches_install_time ON batches (install_id, received_at);
CREATE INDEX batches_retention ON batches (received_at);
