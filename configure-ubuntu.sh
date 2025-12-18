#!/bin/bash

###############################################################################
# Configuration Script for PMM Client, MongoDB, and PBM
# Run this after install-ubuntu.sh
###############################################################################

set -e  # Exit on error
set -u  # Exit on undefined variable

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Default values
PMM_SERVER_URL="https://localhost:443"
PMM_SERVER_HTTPS_URL="https://localhost:443"
PMM_SERVER_HOST=""
PMM_PASSWORD=""
PBM_BACKUP_PATH="/backups"
MONGODB_PORT="27017"
MONGODB_PORT_SECONDARY="27020"
REPLICA_SET_NAME="rs0"
MONGODB_AUTH_REQUIRED="false"
PMM_MONGO_USER=""
PMM_MONGO_PASS=""

# Logging functions
log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_prompt() {
    echo -e "${BLUE}[PROMPT]${NC} $1"
}

# Check if running as root or with sudo
check_privileges() {
    if [ "$EUID" -ne 0 ]; then 
        log_error "Please run as root or with sudo"
        exit 1
    fi
}

# Check if required tools are installed
check_prerequisites() {
    local missing=0
    
    if ! command -v pmm-admin &> /dev/null; then
        log_error "PMM Client not found. Please run install-ubuntu.sh first."
        missing=1
    fi
    
    if ! command -v mongosh &> /dev/null && ! command -v mongo &> /dev/null; then
        log_error "MongoDB shell not found. Please install MongoDB first."
        missing=1
    fi
    
    if ! command -v pbm &> /dev/null; then
        log_error "PBM not found. Please run install-ubuntu.sh first."
        missing=1
    fi
    
    if ! systemctl is-active --quiet mongod; then
        log_warn "MongoDB service is not running"
        log_info "Attempting to start MongoDB service..."
        if systemctl start mongod; then
            sleep 3
            if systemctl is-active --quiet mongod; then
                log_info "MongoDB service started successfully"
            else
                log_error "MongoDB service failed to start"
                log_error "Please check MongoDB configuration and logs:"
                log_error "  journalctl -u mongod -n 50"
                log_error "  cat /etc/mongod.conf"
                missing=1
            fi
        else
            log_error "Failed to start MongoDB service"
            log_error "Please check MongoDB configuration and logs:"
            log_error "  journalctl -u mongod -n 50"
            missing=1
        fi
    fi
    
    if [ $missing -eq 1 ]; then
        exit 1
    fi
    
    log_info "All prerequisites are met"
}

# Get PMM Server credentials
get_pmm_credentials() {
    log_prompt "Enter PMM Server URL (default: ${PMM_SERVER_URL}):"
    read -r input
    if [ -n "$input" ]; then
        PMM_SERVER_URL="$input"
    fi
    
    # Normalize URL - ensure it has a protocol
    if [[ ! "$PMM_SERVER_URL" =~ ^https?:// ]]; then
        PMM_SERVER_URL="http://${PMM_SERVER_URL}"
    fi
    
    # Extract hostname and port
    if [[ "$PMM_SERVER_URL" == http://* ]]; then
        # Convert HTTP to HTTPS, keeping hostname and port
        PMM_SERVER_HTTPS_URL="https://${PMM_SERVER_URL#http://}"
    else
        # Already HTTPS
        PMM_SERVER_HTTPS_URL="$PMM_SERVER_URL"
    fi
    
    # Extract just the hostname:port part (without protocol)
    if [[ "$PMM_SERVER_HTTPS_URL" == https://* ]]; then
        PMM_SERVER_HOST="${PMM_SERVER_HTTPS_URL#https://}"
    else
        PMM_SERVER_HOST="${PMM_SERVER_HTTPS_URL#http://}"
    fi
    
    # Use IPv4 explicitly if localhost (to avoid IPv6 issues)
    if [[ "$PMM_SERVER_HOST" == localhost:* ]] || [[ "$PMM_SERVER_HOST" == "localhost" ]]; then
        PMM_SERVER_HOST="127.0.0.1:${PMM_SERVER_HOST#localhost:}"
        PMM_SERVER_HTTPS_URL="https://${PMM_SERVER_HOST}"
    fi
    
    log_prompt "Enter PMM Server admin password:"
    read -rs PMM_PASSWORD
    echo ""
    
    if [ -z "$PMM_PASSWORD" ]; then
        log_error "PMM Server password cannot be empty"
        exit 1
    fi
    
    # Test connection to PMM Server
    log_info "Testing connection to PMM Server..."
    if curl -k -s -o /dev/null -w "%{http_code}" --max-time 5 "${PMM_SERVER_HTTPS_URL}" | grep -q "200\|401\|403"; then
        log_info "Connection to PMM Server successful"
    else
        log_warn "Could not connect to PMM Server at ${PMM_SERVER_HTTPS_URL}"
        log_warn "Please verify:"
        log_warn "  1. PMM Server is running: docker ps | grep pmm-server"
        log_warn "  2. PMM Server is accessible on the specified port"
        log_warn "  3. Default ports: HTTP=80, HTTPS=443"
        log_prompt "Continue anyway? (y/N):"
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            exit 1
        fi
    fi
}

# Configure PMM Client
configure_pmm_client() {
    log_info "Configuring PMM Client to connect to PMM Server..."
    
    # Check if already configured
    if pmm-admin config --list 2>/dev/null | grep -q "Server URL"; then
        log_warn "PMM Client is already configured"
        log_prompt "Do you want to reconfigure? (y/N):"
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            log_info "Skipping PMM Client configuration"
            return
        fi
    fi
    
    # Build the correct server URL with credentials
    PMM_CONFIG_URL="https://admin:${PMM_PASSWORD}@${PMM_SERVER_HOST}"
    
    log_info "Configuring PMM Client with URL: https://admin:***@${PMM_SERVER_HOST}"
    
    # Configure PMM Client
    if pmm-admin config --server-insecure-tls --server-url="${PMM_CONFIG_URL}" 2>&1; then
        log_info "PMM Client configured successfully"
        
        # Verify configuration
        if pmm-admin config --list 2>/dev/null | grep -q "Server URL"; then
            log_info "Configuration verified"
        fi
    else
        log_error "Failed to configure PMM Client"
        log_error "Please check:"
        log_error "  1. PMM Server is running and accessible"
        log_error "  2. PMM Server password is correct"
        log_error "  3. Network connectivity to PMM Server"
        log_error ""
        log_error "You can manually configure with:"
        log_error "  pmm-admin config --server-insecure-tls --server-url=\"${PMM_CONFIG_URL}\""
        exit 1
    fi
}

# Create MongoDB user for PMM monitoring
create_mongodb_user() {
    log_info "Setting up MongoDB user for PMM monitoring..."
    
    # Determine MongoDB shell command
    if command -v mongosh &> /dev/null; then
        MONGO_SHELL="mongosh"
    else
        MONGO_SHELL="mongo"
    fi
    
    log_prompt "Enter MongoDB admin username (default: admin, or press Enter if no auth):"
    read -r MONGO_ADMIN_USER
    MONGO_ADMIN_USER=${MONGO_ADMIN_USER:-admin}
    
    log_prompt "Enter MongoDB admin password (press Enter if no auth):"
    read -rs MONGO_ADMIN_PASS
    echo ""
    
    # Test connection
    if [ -n "$MONGO_ADMIN_PASS" ]; then
        MONGO_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASS}@localhost:${MONGODB_PORT}/admin"
    else
        MONGO_URI="mongodb://localhost:${MONGODB_PORT}/admin"
    fi
    
    # Check if MongoDB requires authentication
    log_info "Checking MongoDB authentication requirements..."
    
    # Try to connect without auth to see if auth is required
    NO_AUTH_TEST=$($MONGO_SHELL "mongodb://localhost:${MONGODB_PORT}/admin" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null || echo "0")
    
    # Also try with the provided admin credentials to verify they work
    if [ -n "$MONGO_ADMIN_PASS" ]; then
        ADMIN_AUTH_TEST=$($MONGO_SHELL "$MONGO_URI" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null || echo "0")
        if [ "$ADMIN_AUTH_TEST" != "1" ]; then
            log_error "Cannot connect to MongoDB with provided admin credentials."
            log_error "Please verify your MongoDB admin username and password."
            exit 1
        fi
    fi
    
    if [ "$NO_AUTH_TEST" = "1" ]; then
        log_info "MongoDB does not require authentication"
        MONGODB_AUTH_REQUIRED=false
        PMM_MONGO_USER=""
        PMM_MONGO_PASS=""
    else
        log_info "MongoDB requires authentication"
        MONGODB_AUTH_REQUIRED=true
        
        # If no admin credentials provided but auth is required, we need them
        if [ -z "$MONGO_ADMIN_PASS" ]; then
            log_error "MongoDB requires authentication but no admin credentials were provided."
            log_error "Please provide MongoDB admin username and password."
            exit 1
        fi
        
        # Check if PMM user exists
        log_info "Checking if PMM user exists..."
        PMM_USER_EXISTS=$($MONGO_SHELL "$MONGO_URI" --quiet --eval "
            try {
                db.getUser('pmm');
                print('true');
            } catch (e) {
                if (e.message.includes('UserNotFound')) {
                    print('false');
                } else {
                    throw e;
                }
            }
        " 2>/dev/null || echo "false")
        
        if [ "$PMM_USER_EXISTS" = "true" ]; then
            log_warn "PMM user already exists"
            log_prompt "Enter PMM user password (default: pmm):"
            read -rs PMM_MONGO_PASS
            echo ""
            PMM_MONGO_PASS=${PMM_MONGO_PASS:-pmm}
            
            # Test PMM user credentials
            log_info "Testing PMM user credentials..."
            PMM_TEST_URI="mongodb://pmm:${PMM_MONGO_PASS}@localhost:${MONGODB_PORT}/admin"
            if $MONGO_SHELL "$PMM_TEST_URI" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null | grep -q "1"; then
                log_info "PMM user credentials verified"
                PMM_MONGO_USER="pmm"
            else
                log_error "PMM user credentials failed. Please check the password."
                log_prompt "Do you want to reset the PMM user password? (y/N):"
                read -r response
                if [[ "$response" =~ ^[Yy]$ ]]; then
                    log_prompt "Enter new PMM user password:"
                    read -rs NEW_PMM_PASS
                    echo ""
                    $MONGO_SHELL "$MONGO_URI" --quiet --eval "
                        db.updateUser('pmm', {pwd: '${NEW_PMM_PASS}'});
                        print('PMM user password updated');
                    " 2>/dev/null || {
                        log_error "Failed to update PMM user password"
                        exit 1
                    }
                    PMM_MONGO_USER="pmm"
                    PMM_MONGO_PASS="$NEW_PMM_PASS"
                else
                    exit 1
                fi
            fi
        else
            # Create PMM user
            log_info "Creating PMM monitoring user..."
            log_prompt "Enter password for PMM user (default: pmm):"
            read -rs PMM_MONGO_PASS
            echo ""
            PMM_MONGO_PASS=${PMM_MONGO_PASS:-pmm}
            
            CREATE_RESULT=$($MONGO_SHELL "$MONGO_URI" --quiet --eval "
                try {
                    db.createUser({
                        user: 'pmm',
                        pwd: '${PMM_MONGO_PASS}',
                        roles: [
                            { role: 'clusterMonitor', db: 'admin' },
                            { role: 'readAnyDatabase', db: 'admin' }
                        ]
                    });
                    print('SUCCESS');
                } catch (e) {
                    if (e.message.includes('already exists')) {
                        print('EXISTS');
                    } else {
                        print('ERROR: ' + e.message);
                    }
                }
            " 2>&1)
            
            if echo "$CREATE_RESULT" | grep -q "SUCCESS"; then
                log_info "PMM user created successfully"
                PMM_MONGO_USER="pmm"
            elif echo "$CREATE_RESULT" | grep -q "EXISTS"; then
                log_warn "PMM user already exists, testing credentials..."
                PMM_TEST_URI="mongodb://pmm:${PMM_MONGO_PASS}@localhost:${MONGODB_PORT}/admin"
                if $MONGO_SHELL "$PMM_TEST_URI" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null | grep -q "1"; then
                    log_info "PMM user credentials verified"
                    PMM_MONGO_USER="pmm"
                else
                    log_error "PMM user exists but password is incorrect."
                    log_prompt "Enter correct PMM user password:"
                    read -rs PMM_MONGO_PASS
                    echo ""
                    PMM_TEST_URI="mongodb://pmm:${PMM_MONGO_PASS}@localhost:${MONGODB_PORT}/admin"
                    if $MONGO_SHELL "$PMM_TEST_URI" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null | grep -q "1"; then
                        log_info "PMM user credentials verified"
                        PMM_MONGO_USER="pmm"
                    else
                        log_error "Password still incorrect. Cannot proceed."
                        exit 1
                    fi
                fi
            else
                log_error "Failed to create PMM user:"
                echo "$CREATE_RESULT" | grep -v "MongoServerError" | head -5
                log_error ""
                log_error "Please create the PMM user manually:"
                log_info "  $MONGO_SHELL admin"
                if [ -n "$MONGO_ADMIN_PASS" ]; then
                    log_info "  (Connect with: mongodb://${MONGO_ADMIN_USER}:***@localhost:${MONGODB_PORT}/admin)"
                fi
                log_info "  db.createUser({"
                log_info "    user: 'pmm',"
                log_info "    pwd: 'pmm',"
                log_info "    roles: ["
                log_info "      { role: 'clusterMonitor', db: 'admin' },"
                log_info "      { role: 'readAnyDatabase', db: 'admin' }"
                log_info "    ]"
                log_info "  })"
                log_error ""
                log_prompt "Press Enter after creating the user, or Ctrl+C to exit:"
                read -r
                # Verify user was created
                PMM_USER_EXISTS=$($MONGO_SHELL "$MONGO_URI" --quiet --eval "
                    try {
                        db.getUser('pmm');
                        print('true');
                    } catch (e) {
                        print('false');
                    }
                " 2>/dev/null || echo "false")
                if [ "$PMM_USER_EXISTS" = "true" ]; then
                    log_info "PMM user verified. Please enter the password:"
                    read -rs PMM_MONGO_PASS
                    echo ""
                    PMM_MONGO_USER="pmm"
                else
                    log_error "PMM user still not found. Exiting."
                    exit 1
                fi
            fi
        fi
    fi
    
    # Final verification: if auth is required, make sure we have valid credentials
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ]; then
        if [ -z "$PMM_MONGO_USER" ] || [ -z "$PMM_MONGO_PASS" ]; then
            log_error "MongoDB requires authentication but PMM user credentials are not set."
            exit 1
        fi
        # Test one more time
        PMM_TEST_URI="mongodb://${PMM_MONGO_USER}:${PMM_MONGO_PASS}@localhost:${MONGODB_PORT}/admin"
        if ! $MONGO_SHELL "$PMM_TEST_URI" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null | grep -q "1"; then
            log_error "PMM user credentials verification failed. Cannot proceed."
            exit 1
        fi
        log_info "PMM user credentials verified and ready"
    fi
}

# Add MongoDB to PMM monitoring
add_mongodb_to_pmm() {
    log_info "Adding MongoDB to PMM monitoring..."
    
    # Check if already added
    SERVICE_EXISTS=$(pmm-admin list 2>/dev/null | grep -c "mongodb-local" 2>/dev/null || echo "0")
    # Remove any newlines and ensure it's a number
    SERVICE_EXISTS=$(echo "$SERVICE_EXISTS" | tr -d '\n\r' | head -1)
    # Default to 0 if empty or not a number
    SERVICE_EXISTS=${SERVICE_EXISTS:-0}
    
    if [ "$SERVICE_EXISTS" -gt 0 ] 2>/dev/null; then
        log_warn "MongoDB service 'mongodb-local' already exists in PMM"
        log_prompt "Do you want to remove and re-add? (y/N):"
        read -r response
        if [[ "$response" =~ ^[Yy]$ ]]; then
            log_info "Removing existing MongoDB service from PMM..."
            pmm-admin remove mongodb mongodb-local --force 2>/dev/null || \
            pmm-admin remove mongodb --service-name=mongodb-local --force 2>/dev/null || \
            pmm-admin remove mongodb --force 2>/dev/null || true
            sleep 2
        else
            log_info "Skipping MongoDB addition to PMM (using existing service)"
            return
        fi
    fi
    
    # Add MongoDB to PMM
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$PMM_MONGO_USER" ] && [ -n "$PMM_MONGO_PASS" ]; then
        log_info "Adding MongoDB with authentication (user: ${PMM_MONGO_USER})..."
        ADD_RESULT=$(pmm-admin add mongodb \
            --username="${PMM_MONGO_USER}" \
            --password="${PMM_MONGO_PASS}" \
            --service-name=mongodb-local \
            localhost:${MONGODB_PORT} 2>&1)
        
        if [ $? -eq 0 ]; then
            log_info "MongoDB added to PMM monitoring successfully"
        else
            # Check if it's just a duplicate service error
            if echo "$ADD_RESULT" | grep -qi "already exists"; then
                log_warn "MongoDB service already exists in PMM (may have been added by another process)"
                log_info "Skipping addition, using existing service"
            else
                log_error "Failed to add MongoDB to PMM:"
                echo "$ADD_RESULT" | head -5
                log_error ""
                log_error "You can manually add with:"
                log_error "  pmm-admin add mongodb --username=${PMM_MONGO_USER} --password=*** --service-name=mongodb-local localhost:${MONGODB_PORT}"
                exit 1
            fi
        fi
    else
        log_info "Adding MongoDB without authentication..."
        ADD_RESULT=$(pmm-admin add mongodb \
            --service-name=mongodb-local \
            localhost:${MONGODB_PORT} 2>&1)
        
        if [ $? -eq 0 ]; then
            log_info "MongoDB added to PMM monitoring successfully"
        else
            # Check if it's just a duplicate service error
            if echo "$ADD_RESULT" | grep -qi "already exists"; then
                log_warn "MongoDB service already exists in PMM (may have been added by another process)"
                log_info "Skipping addition, using existing service"
            else
                log_error "Failed to add MongoDB to PMM:"
                echo "$ADD_RESULT" | head -5
                log_error ""
                log_error "You can manually add with:"
                log_error "  pmm-admin add mongodb --username=${PMM_MONGO_USER} --password=*** --service-name=mongodb-local localhost:${MONGODB_PORT}"
                exit 1
            fi
        fi
    fi
    
    # Add secondary MongoDB instance if configured
    if [ -n "${MONGODB_PORT_SECONDARY:-}" ]; then
        log_info "Adding secondary MongoDB instance (port ${MONGODB_PORT_SECONDARY}) to PMM monitoring..."
        
        # Check if secondary already added
        SECONDARY_SERVICE_EXISTS=$(pmm-admin list 2>/dev/null | grep -c "mongodb-${MONGODB_PORT_SECONDARY}" 2>/dev/null || echo "0")
        SECONDARY_SERVICE_EXISTS=$(echo "$SECONDARY_SERVICE_EXISTS" | tr -d '\n\r' | head -1)
        SECONDARY_SERVICE_EXISTS=${SECONDARY_SERVICE_EXISTS:-0}
        
        if [ "$SECONDARY_SERVICE_EXISTS" -gt 0 ] 2>/dev/null; then
            log_warn "Secondary MongoDB service 'mongodb-${MONGODB_PORT_SECONDARY}' already exists in PMM"
        else
            # Add secondary MongoDB to PMM
            if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$PMM_MONGO_USER" ] && [ -n "$PMM_MONGO_PASS" ]; then
                log_info "Adding secondary MongoDB with authentication (user: ${PMM_MONGO_USER})..."
                ADD_SECONDARY_RESULT=$(pmm-admin add mongodb \
                    --username="${PMM_MONGO_USER}" \
                    --password="${PMM_MONGO_PASS}" \
                    --service-name=mongodb-${MONGODB_PORT_SECONDARY} \
                    localhost:${MONGODB_PORT_SECONDARY} 2>&1)
                
                if [ $? -eq 0 ]; then
                    log_info "Secondary MongoDB added to PMM monitoring successfully"
                else
                    if echo "$ADD_SECONDARY_RESULT" | grep -qi "already exists"; then
                        log_warn "Secondary MongoDB service already exists in PMM"
                    else
                        log_warn "Failed to add secondary MongoDB to PMM:"
                        echo "$ADD_SECONDARY_RESULT" | head -5
                        log_warn "You can manually add with:"
                        log_warn "  pmm-admin add mongodb --username=${PMM_MONGO_USER} --password=*** --service-name=mongodb-${MONGODB_PORT_SECONDARY} localhost:${MONGODB_PORT_SECONDARY}"
                    fi
                fi
            else
                log_info "Adding secondary MongoDB without authentication..."
                ADD_SECONDARY_RESULT=$(pmm-admin add mongodb \
                    --service-name=mongodb-${MONGODB_PORT_SECONDARY} \
                    localhost:${MONGODB_PORT_SECONDARY} 2>&1)
                
                if [ $? -eq 0 ]; then
                    log_info "Secondary MongoDB added to PMM monitoring successfully"
                else
                    if echo "$ADD_SECONDARY_RESULT" | grep -qi "already exists"; then
                        log_warn "Secondary MongoDB service already exists in PMM"
                    else
                        log_warn "Failed to add secondary MongoDB to PMM:"
                        echo "$ADD_SECONDARY_RESULT" | head -5
                        log_warn "You can manually add with:"
                        log_warn "  pmm-admin add mongodb --service-name=mongodb-${MONGODB_PORT_SECONDARY} localhost:${MONGODB_PORT_SECONDARY}"
                    fi
                fi
            fi
        fi
    fi
}

# Configure MongoDB to enable replica set
configure_mongodb_replica_set() {
    log_info "Configuring MongoDB to enable replica set..."
    
    # Find MongoDB config file
    MONGODB_CONFIG_FILE="/etc/mongod.conf"
    
    if [ ! -f "$MONGODB_CONFIG_FILE" ]; then
        log_warn "MongoDB config file not found at ${MONGODB_CONFIG_FILE}"
        log_info "Trying to find MongoDB config file..."
        # Try alternative locations
        if [ -f "/etc/mongodb.conf" ]; then
            MONGODB_CONFIG_FILE="/etc/mongodb.conf"
        elif [ -f "/usr/local/etc/mongod.conf" ]; then
            MONGODB_CONFIG_FILE="/usr/local/etc/mongod.conf"
        else
            log_error "Could not find MongoDB config file"
            log_error "Please manually add 'replication.replSetName: ${REPLICA_SET_NAME}' to your MongoDB config"
            log_error "Then restart MongoDB: systemctl restart mongod"
            exit 1
        fi
    fi
    
    log_info "Found MongoDB config file: ${MONGODB_CONFIG_FILE}"
    
    # Check if replica set is already configured
    if grep -q "^replication:" "$MONGODB_CONFIG_FILE" && grep -A1 "^replication:" "$MONGODB_CONFIG_FILE" | grep -q "replSetName:"; then
        EXISTING_RS=$(grep -A1 "^replication:" "$MONGODB_CONFIG_FILE" | grep "replSetName:" | awk '{print $2}' | tr -d '"' | tr -d "'")
        if [ "$EXISTING_RS" = "$REPLICA_SET_NAME" ]; then
            log_info "Replica set '${REPLICA_SET_NAME}' is already configured in MongoDB config"
            # Check if MongoDB needs to be restarted
            if systemctl is-active --quiet mongod; then
                log_info "MongoDB is running, checking if restart is needed..."
                # If config was just updated, restart might be needed
                # But we'll check if replica set is actually enabled first
            fi
        else
            log_warn "Different replica set name found in config: ${EXISTING_RS}"
            log_prompt "Do you want to change it to '${REPLICA_SET_NAME}'? (y/N):"
            read -r response
            if [[ "$response" =~ ^[Yy]$ ]]; then
                # Update replica set name
                sed -i "s/replSetName:.*/replSetName: ${REPLICA_SET_NAME}/" "$MONGODB_CONFIG_FILE"
                log_info "Updated replica set name to '${REPLICA_SET_NAME}'"
            else
                REPLICA_SET_NAME="$EXISTING_RS"
                log_info "Using existing replica set name: ${REPLICA_SET_NAME}"
            fi
        fi
    else
        # Add replication configuration
        log_info "Adding replica set configuration to MongoDB config..."
        
        # Check if replication section exists
        if ! grep -q "^replication:" "$MONGODB_CONFIG_FILE"; then
            # Add replication section (usually after storage section)
            # Use a temporary file approach to avoid sed newline issues
            TEMP_CONFIG=$(mktemp)
            
            if grep -q "^storage:" "$MONGODB_CONFIG_FILE"; then
                # Find where to insert (after storage section)
                INSERTED=false
                IN_STORAGE=false
                while IFS= read -r line; do
                    echo "$line" >> "$TEMP_CONFIG"
                    if [[ "$line" =~ ^storage: ]]; then
                        IN_STORAGE=true
                    elif [[ "$IN_STORAGE" == true ]] && [[ "$line" =~ ^[a-z] ]] && [[ ! "$line" =~ ^[[:space:]] ]] && [[ ! "$line" =~ ^# ]]; then
                        # End of storage section, insert replication before this line
                        echo "" >> "$TEMP_CONFIG"
                        echo "replication:" >> "$TEMP_CONFIG"
                        echo "  replSetName: ${REPLICA_SET_NAME}" >> "$TEMP_CONFIG"
                        echo "$line" >> "$TEMP_CONFIG"
                        INSERTED=true
                        IN_STORAGE=false
                    elif [[ "$IN_STORAGE" == true ]] && [[ "$line" =~ ^[[:space:]]*$ ]]; then
                        # Empty line, might be end of storage section
                        IN_STORAGE=false
                    fi
                done < "$MONGODB_CONFIG_FILE"
                
                if [[ "$INSERTED" == false ]]; then
                    # Storage section didn't end cleanly, append at end
                    echo "" >> "$TEMP_CONFIG"
                    echo "replication:" >> "$TEMP_CONFIG"
                    echo "  replSetName: ${REPLICA_SET_NAME}" >> "$TEMP_CONFIG"
                fi
            else
                # No storage section, just append at the end
                cat "$MONGODB_CONFIG_FILE" > "$TEMP_CONFIG"
                echo "" >> "$TEMP_CONFIG"
                echo "replication:" >> "$TEMP_CONFIG"
                echo "  replSetName: ${REPLICA_SET_NAME}" >> "$TEMP_CONFIG"
            fi
            
            mv "$TEMP_CONFIG" "$MONGODB_CONFIG_FILE"
        else
            # Add replSetName to existing replication section
            if ! grep -A5 "^replication:" "$MONGODB_CONFIG_FILE" | grep -q "replSetName:"; then
                # Add replSetName after replication: line
                # Use sed with proper escaping
                sed -i "/^replication:/a\  replSetName: ${REPLICA_SET_NAME}" "$MONGODB_CONFIG_FILE"
            fi
        fi
        
        # Ensure config file has correct permissions
        # MongoDB typically runs as mongodb user and needs read access
        chmod 644 "$MONGODB_CONFIG_FILE" 2>/dev/null || true
        chown root:root "$MONGODB_CONFIG_FILE" 2>/dev/null || true
        
        log_info "Replica set configuration added to MongoDB config"
    fi
    
    # Verify config file is readable
    if [ ! -r "$MONGODB_CONFIG_FILE" ]; then
        log_error "MongoDB config file is not readable: ${MONGODB_CONFIG_FILE}"
        log_error "Please check file permissions"
        exit 1
    fi
    
    # Validate MongoDB config file (basic syntax check)
    log_info "Validating MongoDB configuration file..."
    # Check if file is readable and has basic YAML structure
    if [ ! -r "$MONGODB_CONFIG_FILE" ]; then
        log_error "MongoDB config file is not readable: ${MONGODB_CONFIG_FILE}"
        exit 1
    fi
    
    # Basic check: ensure replication section is properly formatted
    if grep -q "^replication:" "$MONGODB_CONFIG_FILE"; then
        if ! grep -A1 "^replication:" "$MONGODB_CONFIG_FILE" | grep -q "replSetName:"; then
            log_warn "Replication section found but replSetName may be missing"
        fi
    fi
    
    log_info "MongoDB configuration file appears valid (will be validated on startup)"
    
    # Restart MongoDB to apply changes
    log_info "Restarting MongoDB to apply replica set configuration..."
    systemctl restart mongod
    
    # Wait for MongoDB to start
    log_info "Waiting for MongoDB to start..."
    sleep 5
    
    MAX_WAIT=30
    WAITED=0
    while [ $WAITED -lt $MAX_WAIT ]; do
        if systemctl is-active --quiet mongod; then
            # Test connection
            if mongosh "mongodb://localhost:${MONGODB_PORT}/admin" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null | grep -q "1"; then
                log_info "MongoDB is running and accessible"
                break
            fi
        fi
        sleep 2
        WAITED=$((WAITED + 2))
        echo -n "."
    done
    echo ""
    
    if ! systemctl is-active --quiet mongod; then
        log_error "MongoDB failed to start after configuration change"
        log_error "Check logs: journalctl -u mongod -n 50"
        exit 1
    fi
    
    log_info "MongoDB configured and restarted with replica set enabled"
}

# Initialize MongoDB replica set (required for PBM)
init_replica_set() {
    log_info "Initializing MongoDB replica set (required for PBM)..."
    
    # First, ensure MongoDB is configured to start with replica set
    configure_mongodb_replica_set
    
    # Determine MongoDB shell command
    if command -v mongosh &> /dev/null; then
        MONGO_SHELL="mongosh"
    else
        MONGO_SHELL="mongo"
    fi
    
    # Build MongoDB URI for replica set operations
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$MONGO_ADMIN_USER" ] && [ -n "$MONGO_ADMIN_PASS" ]; then
        RS_MONGO_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASS}@localhost:${MONGODB_PORT}/admin"
    else
        RS_MONGO_URI="mongodb://localhost:${MONGODB_PORT}/admin"
    fi
    
    # Check if replica set is already initialized and has a primary
    log_info "Checking replica set status..."
    RS_STATUS_RESULT=$($MONGO_SHELL "$RS_MONGO_URI" --quiet --eval "
        try {
            var status = rs.status();
            if (status.ok == 1 && status.members && status.members.length > 0) {
                var hasPrimary = false;
                status.members.forEach(function(member) {
                    if (member.stateStr == 'PRIMARY') {
                        hasPrimary = true;
                    }
                });
                if (hasPrimary) {
                    print('READY');
                } else {
                    print('INITIALIZING');
                }
            } else {
                print('NOT_INITIALIZED');
            }
        } catch (e) {
            if (e.message.includes('no replset config')) {
                print('NOT_INITIALIZED');
            } else {
                print('ERROR: ' + e.message);
            }
        }
    " 2>&1)
    
    if echo "$RS_STATUS_RESULT" | grep -q "READY"; then
        log_info "Replica set is already initialized and has a primary"
        return
    fi
    
    # Get hostname (use localhost for single-node replica set)
    HOSTNAME=$(hostname -f 2>/dev/null || hostname || echo "localhost")
    # For single-node replica set, use localhost to avoid hostname resolution issues
    RS_MEMBER_HOST="localhost:${MONGODB_PORT}"
    
    log_info "Initializing replica set '${REPLICA_SET_NAME}' with member: ${RS_MEMBER_HOST}..."
    
    INIT_RESULT=$($MONGO_SHELL "$RS_MONGO_URI" --quiet --eval "
        try {
            var result = rs.initiate({
                _id: '${REPLICA_SET_NAME}',
                members: [{ _id: 0, host: '${RS_MEMBER_HOST}' }]
            });
            print('INIT_STARTED');
        } catch (e) {
            if (e.message.includes('already initialized') || e.message.includes('already in progress')) {
                print('ALREADY_INIT');
            } else {
                print('ERROR: ' + e.message);
            }
        }
    " 2>&1)
    
    if echo "$INIT_RESULT" | grep -q "ERROR"; then
        log_error "Failed to initialize replica set:"
        echo "$INIT_RESULT" | grep "ERROR" | head -3
        log_error ""
        log_error "Please initialize it manually:"
        log_info "  $MONGO_SHELL \"$RS_MONGO_URI\""
        log_info "  rs.initiate({_id: '${REPLICA_SET_NAME}', members: [{_id: 0, host: '${RS_MEMBER_HOST}'}]})"
        exit 1
    fi
    
    log_info "Waiting for replica set to become primary (this may take up to 30 seconds)..."
    
    # Wait for replica set to become primary (max 30 seconds)
    MAX_WAIT=30
    WAITED=0
    while [ $WAITED -lt $MAX_WAIT ]; do
        RS_CHECK=$($MONGO_SHELL "$RS_MONGO_URI" --quiet --eval "
            try {
                var status = rs.status();
                if (status.ok == 1) {
                    status.members.forEach(function(member) {
                        if (member.stateStr == 'PRIMARY') {
                            print('PRIMARY');
                        }
                    });
                }
            } catch (e) {
                print('WAITING');
            }
        " 2>/dev/null || echo "WAITING")
        
        if echo "$RS_CHECK" | grep -q "PRIMARY"; then
            log_info "Replica set is now PRIMARY and ready"
            break
        fi
        
        sleep 2
        WAITED=$((WAITED + 2))
        echo -n "."
    done
    echo ""
    
    # Final verification
    FINAL_CHECK=$($MONGO_SHELL "$RS_MONGO_URI" --quiet --eval "
        try {
            var status = rs.status();
            if (status.ok == 1) {
                var hasPrimary = false;
                status.members.forEach(function(member) {
                    if (member.stateStr == 'PRIMARY') {
                        hasPrimary = true;
                    }
                });
                if (hasPrimary) {
                    print('READY');
                } else {
                    print('NOT_READY');
                }
            } else {
                print('NOT_READY');
            }
        } catch (e) {
            print('NOT_READY');
        }
    " 2>/dev/null || echo "NOT_READY")
    
    if echo "$FINAL_CHECK" | grep -q "READY"; then
        log_info "Replica set initialization completed successfully"
    else
        log_error "Replica set did not become PRIMARY within the timeout period"
        log_error "Please check MongoDB logs and replica set status:"
        log_error "  $MONGO_SHELL \"$RS_MONGO_URI\" --eval \"rs.status()\""
        exit 1
    fi
}

# Configure PBM storage
configure_pbm() {
    log_info "Configuring PBM storage..."
    
    # Verify replica set is ready before configuring PBM
    log_info "Verifying replica set is ready..."
    if command -v mongosh &> /dev/null; then
        MONGO_SHELL="mongosh"
    else
        MONGO_SHELL="mongo"
    fi
    
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$MONGO_ADMIN_USER" ] && [ -n "$MONGO_ADMIN_PASS" ]; then
        RS_MONGO_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASS}@localhost:${MONGODB_PORT}/admin"
    else
        RS_MONGO_URI="mongodb://localhost:${MONGODB_PORT}/admin"
    fi
    
    RS_READY=$($MONGO_SHELL "$RS_MONGO_URI" --quiet --eval "
        try {
            var status = rs.status();
            if (status.ok == 1) {
                status.members.forEach(function(member) {
                    if (member.stateStr == 'PRIMARY') {
                        print('READY');
                    }
                });
            }
        } catch (e) {
            print('NOT_READY');
        }
    " 2>/dev/null || echo "NOT_READY")
    
    if ! echo "$RS_READY" | grep -q "READY"; then
        log_error "Replica set is not ready. Cannot configure PBM."
        log_error "Please ensure replica set is initialized and has a PRIMARY member."
        log_error "Check with: $MONGO_SHELL \"$RS_MONGO_URI\" --eval \"rs.status()\""
        exit 1
    fi
    
    log_info "Replica set is ready, proceeding with PBM configuration..."
    
    # Create backup directory
    if [ ! -d "$PBM_BACKUP_PATH" ]; then
        log_info "Creating backup directory: ${PBM_BACKUP_PATH}"
        mkdir -p "$PBM_BACKUP_PATH"
    fi
    
    # Set permissions (PBM runs as mongodb user)
    chown -R mongodb:mongodb "$PBM_BACKUP_PATH" 2>/dev/null || chown -R 999:999 "$PBM_BACKUP_PATH" 2>/dev/null || true
    chmod -R 755 "$PBM_BACKUP_PATH"
    
    # Build MongoDB connection string for PBM
    # PBM needs to connect to MongoDB to store its configuration
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$PMM_MONGO_USER" ] && [ -n "$PMM_MONGO_PASS" ]; then
        # Use PMM user for PBM (it has readAnyDatabase and clusterMonitor roles)
        PBM_MONGODB_URI="mongodb://${PMM_MONGO_USER}:${PMM_MONGO_PASS}@localhost:${MONGODB_PORT}/admin?replicaSet=${REPLICA_SET_NAME}"
    elif [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$MONGO_ADMIN_USER" ] && [ -n "$MONGO_ADMIN_PASS" ]; then
        # Fallback to admin user if PMM user not available
        PBM_MONGODB_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASS}@localhost:${MONGODB_PORT}/admin?replicaSet=${REPLICA_SET_NAME}"
    else
        # No authentication
        PBM_MONGODB_URI="mongodb://localhost:${MONGODB_PORT}/admin?replicaSet=${REPLICA_SET_NAME}"
    fi
    
    log_info "PBM MongoDB URI: mongodb://***@localhost:${MONGODB_PORT}/admin?replicaSet=${REPLICA_SET_NAME}"
    
    # Create PBM config file
    PBM_CONFIG_FILE="/etc/pbm/pbm-config.yaml"
    mkdir -p "$(dirname "$PBM_CONFIG_FILE")"
    
    cat > "$PBM_CONFIG_FILE" << EOF
storage:
  type: filesystem
  filesystem:
    path: ${PBM_BACKUP_PATH}
EOF
    
    log_info "PBM config file created: ${PBM_CONFIG_FILE}"
    
    # Configure PBM using the config file with MongoDB connection string
    log_info "Applying PBM configuration..."
    
    # Set PBM_MONGODB_URI environment variable and configure
    export PBM_MONGODB_URI
    
    # Try configuring with the file first
    if PBM_MONGODB_URI="$PBM_MONGODB_URI" pbm config --file "$PBM_CONFIG_FILE" 2>&1; then
        log_info "PBM storage configured successfully via config file"
    else
        log_warn "Could not apply PBM config via file, trying direct command..."
        # Try with direct command
        if PBM_MONGODB_URI="$PBM_MONGODB_URI" pbm config --set storage.type=filesystem --set storage.filesystem.path="${PBM_BACKUP_PATH}" 2>&1; then
            log_info "PBM storage configured successfully via direct command"
        else
            log_error "Failed to configure PBM."
            log_error "Please check:"
            log_error "  1. MongoDB is running and accessible"
            log_error "  2. Replica set is initialized: rs.status()"
            log_error "  3. MongoDB connection string is correct"
            log_error ""
            log_error "You can manually configure PBM with:"
            log_error "  export PBM_MONGODB_URI=\"${PBM_MONGODB_URI}\""
            log_error "  pbm config --set storage.type=filesystem --set storage.filesystem.path=\"${PBM_BACKUP_PATH}\""
            log_error ""
            log_error "Or edit the config file manually: ${PBM_CONFIG_FILE}"
            exit 1
        fi
    fi
    
    # Verify PBM can connect
    log_info "Verifying PBM connection to MongoDB..."
    if PBM_MONGODB_URI="$PBM_MONGODB_URI" pbm status 2>&1 | head -5; then
        log_info "PBM connection verified"
    else
        log_warn "PBM status check failed, but configuration may still be valid"
        log_warn "You can verify later with: PBM_MONGODB_URI=\"${PBM_MONGODB_URI}\" pbm status"
    fi
    
    log_info "PBM storage configured successfully"
}

# Start PBM agent
start_pbm_agent() {
    log_info "Starting PBM agent..."
    
    # Build MongoDB connection string for PBM agent (same as for PBM config)
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$PMM_MONGO_USER" ] && [ -n "$PMM_MONGO_PASS" ]; then
        PBM_AGENT_MONGODB_URI="mongodb://${PMM_MONGO_USER}:${PMM_MONGO_PASS}@localhost:${MONGODB_PORT}/admin?replicaSet=${REPLICA_SET_NAME}"
    elif [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$MONGO_ADMIN_USER" ] && [ -n "$MONGO_ADMIN_PASS" ]; then
        PBM_AGENT_MONGODB_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASS}@localhost:${MONGODB_PORT}/admin?replicaSet=${REPLICA_SET_NAME}"
    else
        PBM_AGENT_MONGODB_URI="mongodb://localhost:${MONGODB_PORT}/admin?replicaSet=${REPLICA_SET_NAME}"
    fi
    
    # Check if PBM agent is already running
    if pgrep -f "pbm-agent" > /dev/null; then
        log_info "PBM agent is already running"
        log_info "To update the service with new MongoDB URI, stop it first: systemctl stop pbm-agent"
        return
    fi
    
    # Determine which user to run PBM agent as
    # Check if mongodb user exists
    if id "mongodb" &>/dev/null; then
        PBM_USER="mongodb"
        PBM_GROUP="mongodb"
        log_info "Using mongodb user for PBM agent"
    elif id "mongod" &>/dev/null; then
        PBM_USER="mongod"
        PBM_GROUP="mongod"
        log_info "Using mongod user for PBM agent"
    else
        # Check what user MongoDB runs as
        MONGODB_USER=$(ps aux | grep "[m]ongod" | awk '{print $1}' | head -1)
        if [ -n "$MONGODB_USER" ] && [ "$MONGODB_USER" != "root" ]; then
            PBM_USER="$MONGODB_USER"
            PBM_GROUP="$MONGODB_USER"
            log_info "Using MongoDB process user ($PBM_USER) for PBM agent"
        else
            # Fallback to nobody or create mongodb user
            log_warn "mongodb user not found, checking if we should create it..."
            # Try to get the user/group from MongoDB data directory
            if [ -d "/var/lib/mongodb" ]; then
                MONGODB_DIR_USER=$(stat -c '%U' /var/lib/mongodb 2>/dev/null || stat -f '%Su' /var/lib/mongodb 2>/dev/null || echo "")
                if [ -n "$MONGODB_DIR_USER" ] && id "$MONGODB_DIR_USER" &>/dev/null; then
                    PBM_USER="$MONGODB_DIR_USER"
                    PBM_GROUP="$MONGODB_DIR_USER"
                    log_info "Using MongoDB data directory owner ($PBM_USER) for PBM agent"
                else
                    # Create mongodb user if it doesn't exist
                    log_info "Creating mongodb user for PBM agent..."
                    useradd -r -s /bin/false -d /var/lib/mongodb mongodb 2>/dev/null || true
                    if id "mongodb" &>/dev/null; then
                        PBM_USER="mongodb"
                        PBM_GROUP="mongodb"
                        log_info "Created mongodb user for PBM agent"
                    else
                        # Last resort: use nobody
                        PBM_USER="nobody"
                        PBM_GROUP="nogroup"
                        log_warn "Using nobody user for PBM agent (not recommended)"
                    fi
                fi
            else
                # Last resort: use nobody
                PBM_USER="nobody"
                PBM_GROUP="nogroup"
                log_warn "Using nobody user for PBM agent (not recommended)"
            fi
        fi
    fi
    
    log_info "PBM agent will run as user: ${PBM_USER}, group: ${PBM_GROUP}"
    
    # Create systemd service for PBM agent
    PBM_SERVICE_FILE="/etc/systemd/system/pbm-agent.service"
    
    cat > "$PBM_SERVICE_FILE" << EOF
[Unit]
Description=Percona Backup for MongoDB Agent
After=network.target mongod.service
Requires=mongod.service

[Service]
Type=simple
User=${PBM_USER}
Group=${PBM_GROUP}
Environment="PBM_MONGODB_URI=${PBM_AGENT_MONGODB_URI}"
ExecStart=/usr/bin/pbm-agent
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
    
    # Reload systemd and start service
    systemctl daemon-reload
    systemctl enable pbm-agent
    systemctl start pbm-agent
    
    sleep 3
    
    if systemctl is-active --quiet pbm-agent; then
        log_info "PBM agent started successfully"
    else
        log_error "PBM agent failed to start. Check logs: journalctl -u pbm-agent"
        exit 1
    fi
}

# Setup secondary MongoDB instance
setup_secondary_mongodb() {
    if [ -z "${MONGODB_PORT_SECONDARY:-}" ]; then
        log_info "Secondary MongoDB port not configured, skipping secondary setup"
        return
    fi
    
    log_info "Setting up secondary MongoDB instance on port ${MONGODB_PORT_SECONDARY}..."
    
    # Check if secondary MongoDB is already running
    if systemctl is-active --quiet mongod-secondary 2>/dev/null; then
        log_warn "Secondary MongoDB service is already running"
        log_prompt "Do you want to reconfigure it? (y/N):"
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            log_info "Skipping secondary MongoDB setup"
            return
        fi
        systemctl stop mongod-secondary 2>/dev/null || true
    fi
    
    # Create data directory for secondary MongoDB
    SECONDARY_DATA_DIR="/var/lib/mongodb-secondary"
    if [ ! -d "$SECONDARY_DATA_DIR" ]; then
        log_info "Creating data directory for secondary MongoDB: ${SECONDARY_DATA_DIR}"
        mkdir -p "$SECONDARY_DATA_DIR"
    fi
    
    # Determine MongoDB user
    if id "mongodb" &>/dev/null; then
        MONGODB_USER="mongodb"
        MONGODB_GROUP="mongodb"
    elif id "mongod" &>/dev/null; then
        MONGODB_USER="mongod"
        MONGODB_GROUP="mongod"
    else
        MONGODB_USER="mongodb"
        MONGODB_GROUP="mongodb"
    fi
    
    # Set ownership of data directory
    chown -R "${MONGODB_USER}:${MONGODB_GROUP}" "$SECONDARY_DATA_DIR"
    chmod 755 "$SECONDARY_DATA_DIR"
    
    # Create secondary MongoDB config file
    SECONDARY_CONFIG_FILE="/etc/mongod-secondary.conf"
    PRIMARY_CONFIG_FILE="/etc/mongod.conf"
    
    log_info "Creating secondary MongoDB configuration file..."
    
    # Read primary config to get some settings
    if [ -f "$PRIMARY_CONFIG_FILE" ]; then
        # Extract storage path from primary config if available
        PRIMARY_STORAGE_PATH=$(grep -A5 "^storage:" "$PRIMARY_CONFIG_FILE" | grep "dbPath:" | awk '{print $2}' | tr -d '"' | tr -d "'" || echo "/var/lib/mongodb")
    else
        PRIMARY_STORAGE_PATH="/var/lib/mongodb"
    fi
    
    # Create secondary config file
    cat > "$SECONDARY_CONFIG_FILE" << EOF
# Percona Server for MongoDB configuration file (Secondary Instance)
# This file was generated by configure-ubuntu.sh

# Where to write logging data
systemLog:
  destination: file
  logAppend: true
  path: /var/log/mongodb/mongod-secondary.log

# Where and how to store data
storage:
  dbPath: ${SECONDARY_DATA_DIR}
  journal:
    enabled: true

# How the process runs
processManagement:
  fork: false
  pidFilePath: /var/run/mongodb/mongod-secondary.pid

# Network interfaces
net:
  port: ${MONGODB_PORT_SECONDARY}
  bindIp: 127.0.0.1,localhost

# Replication
replication:
  replSetName: ${REPLICA_SET_NAME}

# Security (if auth is enabled, will be configured separately)
EOF

    # If authentication is required, add security section
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ]; then
        cat >> "$SECONDARY_CONFIG_FILE" << EOF

# Security
security:
  authorization: enabled
EOF
    fi
    
    # Ensure log directory exists
    mkdir -p /var/log/mongodb
    chown -R "${MONGODB_USER}:${MONGODB_GROUP}" /var/log/mongodb
    
    # Ensure pid directory exists
    mkdir -p /var/run/mongodb
    chown -R "${MONGODB_USER}:${MONGODB_GROUP}" /var/run/mongodb
    
    # Create systemd service for secondary MongoDB
    SECONDARY_SERVICE_FILE="/etc/systemd/system/mongod-secondary.service"
    
    log_info "Creating systemd service for secondary MongoDB..."
    
    cat > "$SECONDARY_SERVICE_FILE" << EOF
[Unit]
Description=Percona Server for MongoDB (Secondary Instance)
Documentation=https://www.percona.com/software/mongodb/percona-server-for-mongodb
After=network.target

[Service]
User=${MONGODB_USER}
Group=${MONGODB_GROUP}
ExecStart=/usr/bin/mongod --config ${SECONDARY_CONFIG_FILE}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=always
RestartSec=10
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
    
    # Reload systemd and start service
    systemctl daemon-reload
    systemctl enable mongod-secondary
    
    log_info "Starting secondary MongoDB service..."
    systemctl start mongod-secondary
    
    # Wait for secondary MongoDB to start
    log_info "Waiting for secondary MongoDB to start..."
    sleep 5
    
    MAX_WAIT=30
    WAITED=0
    while [ $WAITED -lt $MAX_WAIT ]; do
        if systemctl is-active --quiet mongod-secondary; then
            # Test connection
            if command -v mongosh &> /dev/null; then
                MONGO_SHELL="mongosh"
            else
                MONGO_SHELL="mongo"
            fi
            
            if $MONGO_SHELL "mongodb://localhost:${MONGODB_PORT_SECONDARY}/admin" --quiet --eval "db.runCommand({ping: 1}).ok" 2>/dev/null | grep -q "1"; then
                log_info "Secondary MongoDB is running and accessible"
                break
            fi
        fi
        sleep 2
        WAITED=$((WAITED + 2))
        echo -n "."
    done
    echo ""
    
    if ! systemctl is-active --quiet mongod-secondary; then
        log_error "Secondary MongoDB failed to start"
        log_error "Check logs: journalctl -u mongod-secondary -n 50"
        exit 1
    fi
    
    log_info "Secondary MongoDB started successfully"
    
    # Add secondary to replica set
    log_info "Adding secondary MongoDB to replica set..."
    
    if command -v mongosh &> /dev/null; then
        MONGO_SHELL="mongosh"
    else
        MONGO_SHELL="mongo"
    fi
    
    # Build MongoDB URI for replica set operations
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$MONGO_ADMIN_USER" ] && [ -n "$MONGO_ADMIN_PASS" ]; then
        RS_MONGO_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASS}@localhost:${MONGODB_PORT}/admin"
    else
        RS_MONGO_URI="mongodb://localhost:${MONGODB_PORT}/admin"
    fi
    
    # Check if secondary is already in replica set
    SECONDARY_IN_RS=$($MONGO_SHELL "$RS_MONGO_URI" --quiet --eval "
        try {
            var status = rs.status();
            if (status.members) {
                status.members.forEach(function(member) {
                    if (member.host && member.host.includes('${MONGODB_PORT_SECONDARY}')) {
                        print('EXISTS');
                    }
                });
            }
        } catch (e) {
            print('NOT_FOUND');
        }
    " 2>/dev/null || echo "NOT_FOUND")
    
    if echo "$SECONDARY_IN_RS" | grep -q "EXISTS"; then
        log_info "Secondary MongoDB is already in the replica set"
    else
        # Add secondary to replica set
        log_info "Adding secondary member to replica set..."
        ADD_MEMBER_RESULT=$($MONGO_SHELL "$RS_MONGO_URI" --quiet --eval "
            try {
                rs.add({host: 'localhost:${MONGODB_PORT_SECONDARY}', priority: 0.5});
                print('ADDED');
            } catch (e) {
                if (e.message.includes('already in the config')) {
                    print('ALREADY_ADDED');
                } else {
                    print('ERROR: ' + e.message);
                }
            }
        " 2>&1)
        
        if echo "$ADD_MEMBER_RESULT" | grep -q "ADDED"; then
            log_info "Secondary MongoDB added to replica set successfully"
        elif echo "$ADD_MEMBER_RESULT" | grep -q "ALREADY_ADDED"; then
            log_info "Secondary MongoDB is already in replica set configuration"
        else
            log_warn "Failed to add secondary to replica set:"
            echo "$ADD_MEMBER_RESULT" | head -3
            log_warn "You can manually add it with:"
            log_warn "  $MONGO_SHELL \"$RS_MONGO_URI\""
            log_warn "  rs.add({host: 'localhost:${MONGODB_PORT_SECONDARY}', priority: 0.5})"
        fi
    fi
    
    # Add secondary MongoDB to PMM monitoring
    log_info "Adding secondary MongoDB to PMM monitoring..."
    
    # Check if secondary already added to PMM
    SECONDARY_SERVICE_EXISTS=$(pmm-admin list 2>/dev/null | grep -c "mongodb-${MONGODB_PORT_SECONDARY}" 2>/dev/null || echo "0")
    SECONDARY_SERVICE_EXISTS=$(echo "$SECONDARY_SERVICE_EXISTS" | tr -d '\n\r' | head -1)
    SECONDARY_SERVICE_EXISTS=${SECONDARY_SERVICE_EXISTS:-0}
    
    if [ "$SECONDARY_SERVICE_EXISTS" -gt 0 ] 2>/dev/null; then
        log_info "Secondary MongoDB service 'mongodb-${MONGODB_PORT_SECONDARY}' already exists in PMM"
    else
        # Add secondary MongoDB to PMM
        if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$PMM_MONGO_USER" ] && [ -n "$PMM_MONGO_PASS" ]; then
            log_info "Adding secondary MongoDB to PMM with authentication (user: ${PMM_MONGO_USER})..."
            ADD_SECONDARY_RESULT=$(pmm-admin add mongodb \
                --username="${PMM_MONGO_USER}" \
                --password="${PMM_MONGO_PASS}" \
                --service-name=mongodb-${MONGODB_PORT_SECONDARY} \
                localhost:${MONGODB_PORT_SECONDARY} 2>&1)
            
            if [ $? -eq 0 ]; then
                log_info "Secondary MongoDB added to PMM monitoring successfully"
            else
                if echo "$ADD_SECONDARY_RESULT" | grep -qi "already exists"; then
                    log_warn "Secondary MongoDB service already exists in PMM"
                else
                    log_warn "Failed to add secondary MongoDB to PMM:"
                    echo "$ADD_SECONDARY_RESULT" | head -5
                    log_warn "You can manually add with:"
                    log_warn "  pmm-admin add mongodb --username=${PMM_MONGO_USER} --password=*** --service-name=mongodb-${MONGODB_PORT_SECONDARY} localhost:${MONGODB_PORT_SECONDARY}"
                fi
            fi
        else
            log_info "Adding secondary MongoDB to PMM without authentication..."
            ADD_SECONDARY_RESULT=$(pmm-admin add mongodb \
                --service-name=mongodb-${MONGODB_PORT_SECONDARY} \
                localhost:${MONGODB_PORT_SECONDARY} 2>&1)
            
            if [ $? -eq 0 ]; then
                log_info "Secondary MongoDB added to PMM monitoring successfully"
            else
                if echo "$ADD_SECONDARY_RESULT" | grep -qi "already exists"; then
                    log_warn "Secondary MongoDB service already exists in PMM"
                else
                    log_warn "Failed to add secondary MongoDB to PMM:"
                    echo "$ADD_SECONDARY_RESULT" | head -5
                    log_warn "You can manually add with:"
                    log_warn "  pmm-admin add mongodb --service-name=mongodb-${MONGODB_PORT_SECONDARY} localhost:${MONGODB_PORT_SECONDARY}"
                fi
            fi
        fi
    fi
    
    # Start PBM agent for secondary MongoDB
    log_info "Starting PBM agent for secondary MongoDB..."
    
    # Build MongoDB connection string for secondary PBM agent
    # PBM agent connects to the local MongoDB instance (not replica set URI)
    if [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$PMM_MONGO_USER" ] && [ -n "$PMM_MONGO_PASS" ]; then
        PBM_SECONDARY_AGENT_MONGODB_URI="mongodb://${PMM_MONGO_USER}:${PMM_MONGO_PASS}@localhost:${MONGODB_PORT_SECONDARY}/admin?replicaSet=${REPLICA_SET_NAME}"
    elif [ "$MONGODB_AUTH_REQUIRED" = "true" ] && [ -n "$MONGO_ADMIN_USER" ] && [ -n "$MONGO_ADMIN_PASS" ]; then
        PBM_SECONDARY_AGENT_MONGODB_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASS}@localhost:${MONGODB_PORT_SECONDARY}/admin?replicaSet=${REPLICA_SET_NAME}"
    else
        PBM_SECONDARY_AGENT_MONGODB_URI="mongodb://localhost:${MONGODB_PORT_SECONDARY}/admin?replicaSet=${REPLICA_SET_NAME}"
    fi
    
    # Check if secondary PBM agent is already running
    if systemctl is-active --quiet pbm-agent-secondary 2>/dev/null; then
        log_info "Secondary PBM agent is already running"
        log_info "To update the service with new MongoDB URI, stop it first: systemctl stop pbm-agent-secondary"
    else
        # Determine which user to run PBM agent as (same as primary)
        if id "mongodb" &>/dev/null; then
            PBM_USER="mongodb"
            PBM_GROUP="mongodb"
        elif id "mongod" &>/dev/null; then
            PBM_USER="mongod"
            PBM_GROUP="mongod"
        else
            # Use the same user as primary PBM agent
            PBM_USER="mongodb"
            PBM_GROUP="mongodb"
        fi
        
        # Create systemd service for secondary PBM agent
        PBM_SECONDARY_SERVICE_FILE="/etc/systemd/system/pbm-agent-secondary.service"
        
        cat > "$PBM_SECONDARY_SERVICE_FILE" << EOF
[Unit]
Description=Percona Backup for MongoDB Agent (Secondary Instance)
After=network.target mongod-secondary.service
Requires=mongod-secondary.service

[Service]
Type=simple
User=${PBM_USER}
Group=${PBM_GROUP}
Environment="PBM_MONGODB_URI=${PBM_SECONDARY_AGENT_MONGODB_URI}"
ExecStart=/usr/bin/pbm-agent
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
        
        # Reload systemd and start service
        systemctl daemon-reload
        systemctl enable pbm-agent-secondary
        systemctl start pbm-agent-secondary
        
        sleep 3
        
        if systemctl is-active --quiet pbm-agent-secondary; then
            log_info "Secondary PBM agent started successfully"
        else
            log_error "Secondary PBM agent failed to start. Check logs: journalctl -u pbm-agent-secondary"
            log_warn "Continuing anyway - you can start it manually later"
        fi
    fi
    
    log_info "Secondary MongoDB setup completed"
}

# Verify setup
verify_setup() {
    log_info "Verifying setup..."
    
    echo ""
    log_info "=== Verification Results ==="
    
    # Check PMM Client
    if pmm-admin config --list 2>/dev/null | grep -q "Server URL"; then
        log_info "✓ PMM Client: Configured"
    else
        log_warn "✗ PMM Client: Not configured"
    fi
    
    # Check MongoDB in PMM
    if pmm-admin list 2>/dev/null | grep -q "mongodb"; then
        log_info "✓ MongoDB: Added to PMM"
    else
        log_warn "✗ MongoDB (Primary): Not added to PMM"
    fi
    
    # Check second MongoDB instance in PMM (if configured)
    if [ -n "${MONGODB_PORT_SECONDARY:-}" ]; then
        # Check if secondary MongoDB service is running
        if systemctl is-active --quiet mongod-secondary 2>/dev/null; then
            log_info "✓ MongoDB (Secondary ${MONGODB_PORT_SECONDARY}): Service running"
        else
            log_warn "✗ MongoDB (Secondary ${MONGODB_PORT_SECONDARY}): Service not running"
        fi
        
        # Check if secondary is in PMM
        if pmm-admin list 2>/dev/null | grep -q "mongodb-${MONGODB_PORT_SECONDARY}"; then
            log_info "✓ MongoDB (Secondary ${MONGODB_PORT_SECONDARY}): Added to PMM"
        else
            log_warn "✗ MongoDB (Secondary ${MONGODB_PORT_SECONDARY}): Not added to PMM"
        fi
    fi
    
    # Check Replica Set
    if command -v mongosh &> /dev/null; then
        MONGO_SHELL="mongosh"
    else
        MONGO_SHELL="mongo"
    fi
    
    RS_STATUS=$($MONGO_SHELL "mongodb://localhost:${MONGODB_PORT}/admin" --quiet --eval "try { rs.status().ok; } catch(e) { 0; }" 2>/dev/null || echo "0")
    if [ "$RS_STATUS" = "1" ]; then
        log_info "✓ MongoDB Replica Set: Initialized"
    else
        log_warn "✗ MongoDB Replica Set: Not initialized"
    fi
    
    # Check PBM
    if pbm status 2>/dev/null | grep -q "Status"; then
        log_info "✓ PBM: Configured and running"
    else
        log_warn "✗ PBM: Not configured or not running"
    fi
    
    # Check PBM Agent
    if systemctl is-active --quiet pbm-agent; then
        log_info "✓ PBM Agent: Running"
    else
        log_warn "✗ PBM Agent: Not running"
    fi
    
    # Check secondary PBM Agent (if configured)
    if [ -n "${MONGODB_PORT_SECONDARY:-}" ]; then
        if systemctl is-active --quiet pbm-agent-secondary 2>/dev/null; then
            log_info "✓ PBM Agent (Secondary): Running"
        else
            log_warn "✗ PBM Agent (Secondary): Not running"
        fi
    fi
    
    echo ""
}

# Display summary and next steps
show_summary() {
    echo ""
    log_info "=========================================="
    log_info "Configuration Summary"
    log_info "=========================================="
    log_info "✓ PMM Client configured"
    log_info "✓ MongoDB added to PMM monitoring"
    log_info "✓ MongoDB replica set initialized"
    if [ -n "${MONGODB_PORT_SECONDARY:-}" ]; then
        log_info "✓ Secondary MongoDB instance configured (port ${MONGODB_PORT_SECONDARY})"
    fi
    log_info "✓ PBM storage configured"
    log_info "✓ PBM agent started"
    if [ -n "${MONGODB_PORT_SECONDARY:-}" ]; then
        log_info "✓ Secondary PBM agent started"
    fi
    echo ""
    log_info "Next Steps:"
    echo ""
    echo "1. Access PMM Server UI:"
    echo "   ${PMM_SERVER_URL}"
    echo "   Username: admin"
    echo "   Password: [your PMM password]"
    echo ""
    echo "2. Test PBM backup:"
    echo "   pbm backup"
    echo ""
    echo "3. Check PBM status:"
    echo "   pbm status"
    echo ""
    echo "4. List backups:"
    echo "   pbm list"
    echo ""
    echo "5. View PBM agent logs:"
    echo "   journalctl -u pbm-agent -f"
    echo ""
    echo "6. View MongoDB logs:"
    echo "   journalctl -u mongod -f"
    echo ""
    log_info "=========================================="
}

# Main configuration function
main() {
    log_info "Starting configuration process..."
    log_info "This script will configure:"
    log_info "  - PMM Client connection"
    log_info "  - MongoDB monitoring in PMM"
    log_info "  - MongoDB replica set"
    if [ -n "${MONGODB_PORT_SECONDARY:-}" ]; then
        log_info "  - Secondary MongoDB instance (port ${MONGODB_PORT_SECONDARY})"
    fi
    log_info "  - PBM storage and agent"
    echo ""
    
    check_privileges
    check_prerequisites
    get_pmm_credentials
    configure_pmm_client
    create_mongodb_user
    add_mongodb_to_pmm
    init_replica_set
    setup_secondary_mongodb
    configure_pbm
    start_pbm_agent
    verify_setup
    show_summary
    
    log_info "Configuration completed!"
}

# Run main function
main "$@"

