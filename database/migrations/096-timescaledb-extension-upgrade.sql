-- Keep the TimescaleDB extension catalog aligned with the server binary when
-- the container image is upgraded (for example 2.29.2 -> 2.32.3).
-- This is a no-op when the extension is already at the image's default version.
ALTER EXTENSION timescaledb UPDATE;
