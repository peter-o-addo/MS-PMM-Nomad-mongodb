#!/bin/sh
set -e

# Fix permissions for backups directory
# PBM runs as mongodb user (uid=1001), so we need to ensure it can write to /backups
echo "Setting up backups directory permissions..."
if [ -d /backups ]; then
    chown -R mongodb:root /backups 2>/dev/null || chown -R 1001:0 /backups 2>/dev/null || true
    chmod -R 775 /backups 2>/dev/null || true
fi

echo "Waiting for MongoDB to be ready..."

# Wait for MongoDB to be reachable using netcat or timeout
# PBM container doesn't have mongosh, so we use a simple TCP check
MONGODB_HOST=$(echo "${PBM_MONGODB_URI}" | sed -n 's/.*:\/\/\([^:]*\):.*/\1/p')
MONGODB_PORT=27017

echo -n "Waiting for MongoDB to be reachable"
MAX_WAIT=60
WAITED=0
while [ $WAITED -lt $MAX_WAIT ]; do
    # Try to connect using timeout and /dev/tcp (works in bash/sh)
    if (timeout 1 bash -c "echo > /dev/tcp/${MONGODB_HOST}/${MONGODB_PORT}" 2>/dev/null) || \
       (command -v nc >/dev/null && nc -z "${MONGODB_HOST}" "${MONGODB_PORT}" 2>/dev/null); then
        echo " - MongoDB is reachable"
        break
    fi
    sleep 2
    WAITED=$((WAITED + 2))
    echo -n "."
done
echo ""

# Give MongoDB a bit more time for replica set to stabilize
# The replica set initialization is handled by mongo-init.js or manually
echo "Waiting for replica set to stabilize..."
sleep 10

# Configure PBM
echo "Configuring PBM..."
pbm config --file /etc/pbm/pbm-config.yaml

# Start PBM agent (it will retry connection if MongoDB isn't ready)
echo "Starting PBM agent..."
# Convert log level to uppercase (PBM expects: D, I, W, E, F)
LOG_LEVEL=$(echo "${PBM_LOG_LEVEL:-I}" | tr '[:lower:]' '[:upper:]' | cut -c1)

# Run agent as mongodb user (uid 1001) if we're root, otherwise run as current user
if [ "$(id -u)" = "0" ]; then
    # We're running as root, switch to mongodb user using su
    su -s /bin/sh mongodb -c "pbm-agent --log-level=${LOG_LEVEL}" &
else
    # Already running as mongodb user
    pbm-agent --log-level="${LOG_LEVEL}" &
fi

# Wait a bit for agent to initialize
sleep 5

# Check if agent started successfully (pgrep may not be available, so we skip this check)
echo "PBM agent started in background"

# Note: pbm-exporter is not available in this PBM version
# If you need metrics, you can use pbm status commands instead

# Keep container running
tail -f /dev/null

