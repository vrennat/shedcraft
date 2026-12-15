CREATE TABLE feedback (
  install_id TEXT NOT NULL CHECK (length(install_id) = 64 AND install_id NOT GLOB '*[^0-9a-f]*'),
  received_at INTEGER NOT NULL,
  schema_version INTEGER NOT NULL,
  message TEXT NOT NULL,
  app_version TEXT NOT NULL,
  build TEXT NOT NULL,
  os_version TEXT NOT NULL,
  hardware_model TEXT NOT NULL,
  screen TEXT NOT NULL,
  song_open INTEGER NOT NULL CHECK (song_open IN (0, 1)),
  song_seconds INTEGER,
  song_bpm REAL,
  song_key TEXT,
  screenshot_key TEXT,
  screenshot_type TEXT
) STRICT;

CREATE INDEX feedback_install_time ON feedback (install_id, received_at);
CREATE INDEX feedback_retention ON feedback (received_at);
