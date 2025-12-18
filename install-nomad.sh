#!/bin/bash

###############################################################################
# Installation Script for HashiCorp Nomad Server and Agent
# on Ubuntu 22.04 LTS or later
###############################################################################

set -e  # Exit on error
set -u  # Exit on undefined variable

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Default values
NOMAD_VERSION="latest"
NOMAD_DATA_DIR="/opt/nomad"
NOMAD_CONFIG_DIR="/etc/nomad.d"
NOMAD_SERVER_ENABLED="true"
NOMAD_CLIENT_ENABLED="true"
NOMAD_BIND_ADDR="0.0.0.0"
NOMAD_SERVER_ADDRESS="127.0.0.1"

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
    echo -e "${YELLOW}[PROMPT]${NC} $1"
}

# Check if running as root or with sudo
check_privileges() {
    if [ "$EUID" -ne 0 ]; then 
        log_error "Please run as root or with sudo"
        exit 1
    fi
}

# Check Ubuntu version
check_ubuntu_version() {
    if [ ! -f /etc/os-release ]; then
        log_error "Cannot determine OS version"
        exit 1
    fi
    
    . /etc/os-release
    if [ "$ID" != "ubuntu" ]; then
        log_warn "This script is designed for Ubuntu. Proceeding anyway..."
    fi
    
    VERSION=$(echo "$VERSION_ID" | cut -d. -f1)
    if [ "$VERSION" -lt 20 ]; then
        log_warn "Ubuntu 20.04 LTS or later is recommended"
    fi
}

# Update system packages
update_system() {
    log_info "Updating package lists..."
    apt-get update -qq
    log_info "Installing required dependencies..."
    apt-get install -y ca-certificates curl gnupg lsb-release wget unzip jq
}

# Install HashiCorp repository
install_hashicorp_repo() {
    log_info "Installing HashiCorp repository..."
    
    if [ -f /etc/apt/sources.list.d/hashicorp.list ]; then
        log_info "HashiCorp repository already configured"
        return
    fi
    
    # Add HashiCorp GPG key
    wget -O- https://apt.releases.hashicorp.com/gpg | \
        gpg --dearmor | \
        tee /usr/share/keyrings/hashicorp-archive-keyring.gpg > /dev/null
    
    # Add HashiCorp repository
    echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] \
        https://apt.releases.hashicorp.com $(lsb_release -cs) main" | \
        tee /etc/apt/sources.list.d/hashicorp.list
    
    apt-get update -qq
    
    log_info "HashiCorp repository installed successfully"
}

# Install Nomad
install_nomad() {
    log_info "Installing Nomad..."
    
    if command -v nomad &> /dev/null; then
        INSTALLED_VERSION=$(nomad version | head -n1 | awk '{print $2}')
        log_info "Nomad is already installed: ${INSTALLED_VERSION}"
        log_prompt "Do you want to reinstall/upgrade? (y/N):"
        read -r response
        if [[ ! "$response" =~ ^[Yy]$ ]]; then
            log_info "Skipping Nomad installation"
            return
        fi
    fi
    
    if [ "$NOMAD_VERSION" = "latest" ]; then
        apt-get install -y nomad
    else
        apt-get install -y nomad="${NOMAD_VERSION}"
    fi
    
    if command -v nomad &> /dev/null; then
        INSTALLED_VERSION=$(nomad version | head -n1 | awk '{print $2}')
        log_info "Nomad installed successfully: ${INSTALLED_VERSION}"
    else
        log_error "Nomad installation failed"
        exit 1
    fi
}

# Create Nomad directories
create_nomad_directories() {
    log_info "Creating Nomad directories..."
    
    # Create data directory
    if [ ! -d "$NOMAD_DATA_DIR" ]; then
        mkdir -p "$NOMAD_DATA_DIR"
        log_info "Created data directory: ${NOMAD_DATA_DIR}"
    fi
    
    # Create config directory
    if [ ! -d "$NOMAD_CONFIG_DIR" ]; then
        mkdir -p "$NOMAD_CONFIG_DIR"
        log_info "Created config directory: ${NOMAD_CONFIG_DIR}"
    fi
    
    # Set ownership (nomad user will be created by package)
    if id "nomad" &>/dev/null; then
        chown -R nomad:nomad "$NOMAD_DATA_DIR" 2>/dev/null || true
        chown -R nomad:nomad "$NOMAD_CONFIG_DIR" 2>/dev/null || true
    fi
}

# Configure Nomad server
configure_nomad_server() {
    log_info "Configuring Nomad server..."
    
    SERVER_CONFIG_FILE="${NOMAD_CONFIG_DIR}/server.hcl"
    
    # Get hostname for server address
    SERVER_HOSTNAME=$(hostname -f 2>/dev/null || hostname || echo "localhost")
    
    cat > "$SERVER_CONFIG_FILE" << EOF
# Nomad Server Configuration
datacenter = "dc1"
data_dir = "${NOMAD_DATA_DIR}"

# Server configuration
server {
  enabled = ${NOMAD_SERVER_ENABLED}
  
  # Number of servers in the cluster (1 for single-node setup)
  bootstrap_expect = 1
  
  # Server addresses
  server_join {
    retry_join = ["${NOMAD_SERVER_ADDRESS}:4648"]
  }
}

# Client configuration (also run as client)
client {
  enabled = ${NOMAD_CLIENT_ENABLED}
  
  # Network configuration
  network_interface = "eth0"
  
  # Resource limits (adjust as needed)
  # cpu_total_compute = 2000
  # memory_total_mb = 4096
}

# Addresses
bind_addr = "${NOMAD_BIND_ADDR}"
addresses {
  http = "${NOMAD_BIND_ADDR}"
  rpc = "${NOMAD_BIND_ADDR}"
  serf = "${NOMAD_BIND_ADDR}"
}

# Ports
ports {
  http = 4646
  rpc = 4647
  serf = 4648
}

# Logging
log_level = "INFO"
log_file = "/var/log/nomad.log"
log_rotate_bytes = 100000000
log_rotate_duration = "24h"

# Plugin configuration
plugin "docker" {
  config {
    allow_privileged = true
    volumes {
      enabled = true
    }
  }
}

plugin "raw_exec" {
  config {
    enabled = true
  }
}
EOF
    
    chmod 644 "$SERVER_CONFIG_FILE"
    log_info "Nomad server configuration created: ${SERVER_CONFIG_FILE}"
}

# Configure Nomad client (if separate)
configure_nomad_client() {
    if [ "$NOMAD_CLIENT_ENABLED" = "true" ] && [ "$NOMAD_SERVER_ENABLED" = "true" ]; then
        log_info "Nomad client is enabled in server configuration (combined mode)"
        return
    fi
    
    log_info "Configuring Nomad client..."
    
    CLIENT_CONFIG_FILE="${NOMAD_CONFIG_DIR}/client.hcl"
    
    cat > "$CLIENT_CONFIG_FILE" << EOF
# Nomad Client Configuration
datacenter = "dc1"
data_dir = "${NOMAD_DATA_DIR}"

# Client configuration
client {
  enabled = ${NOMAD_CLIENT_ENABLED}
  
  # Server addresses
  servers = ["${NOMAD_SERVER_ADDRESS}:4647"]
  
  # Network configuration
  network_interface = "eth0"
  
  # Resource limits (adjust as needed)
  # cpu_total_compute = 2000
  # memory_total_mb = 4096
}

# Addresses
bind_addr = "${NOMAD_BIND_ADDR}"
addresses {
  http = "${NOMAD_BIND_ADDR}"
  rpc = "${NOMAD_BIND_ADDR}"
}

# Ports
ports {
  http = 4646
  rpc = 4647
}

# Logging
log_level = "INFO"
log_file = "/var/log/nomad.log"
log_rotate_bytes = 100000000
log_rotate_duration = "24h"

# Plugin configuration
plugin "docker" {
  config {
    allow_privileged = true
    volumes {
      enabled = true
    }
  } 
}

plugin "raw_exec" {
  config {
    enabled = true
  }
}
EOF
    
    chmod 644 "$CLIENT_CONFIG_FILE"
    log_info "Nomad client configuration created: ${CLIENT_CONFIG_FILE}"
}

# Start and enable Nomad service
start_nomad_service() {
    log_info "Starting and enabling Nomad service..."
    
    # Check if Nomad is already running
    if systemctl is-active --quiet nomad; then
        log_warn "Nomad service is already running"
        log_info "Restarting Nomad to apply new configuration..."
        systemctl restart nomad
    else
        # Enable and start Nomad
        systemctl enable nomad
        systemctl start nomad
    fi
    
    # Wait for Nomad to start
    sleep 5
    
    if systemctl is-active --quiet nomad; then
        log_info "Nomad service started successfully"
    else
        log_error "Nomad service failed to start. Check logs: journalctl -u nomad -n 50"
        exit 1
    fi
    
    # Wait a bit more for Nomad to fully initialize
    sleep 3
    
    # Check Nomad status - wait for node to be ready
    log_info "Waiting for Nomad node to be ready..."
    MAX_WAIT=60
    WAITED=0
    NODE_READY=false
    
    # Filter string to check for ready node with healthy raw_exec driver
    FILTER_STRING='Status == "ready" and "raw_exec" in Drivers and Drivers.raw_exec.Healthy == true'
    
    while [ $WAITED -lt $MAX_WAIT ]; do
        # Check if node matches the filter criteria
        # Use -json output and count nodes, or check if any output exists
        FILTER_OUTPUT=$(nomad node status -filter "${FILTER_STRING}" 2>/dev/null || echo "")
        
        # Count nodes by looking for node IDs (hexadecimal strings at start of line)
        # Or check if we get any non-header lines
        if [ -n "$FILTER_OUTPUT" ]; then
            NODE_COUNT=$(echo "$FILTER_OUTPUT" | grep -E "^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}" | wc -l | tr -d ' ')
            # Ensure NODE_COUNT is a number
            if ! [[ "$NODE_COUNT" =~ ^[0-9]+$ ]]; then
                NODE_COUNT=0
            fi
        else
            NODE_COUNT=0
        fi
        
        if [ "$NODE_COUNT" -gt 0 ]; then
            NODE_READY=true
            log_info "Nomad node is ready and raw_exec driver is healthy"
            break
        fi
        
        sleep 2
        WAITED=$((WAITED + 2))
        echo -n "."
    done
    echo ""
    
    if [ "$NODE_READY" = "false" ]; then
        log_warn "Nomad node may still be initializing (waited ${WAITED}s)"
        log_warn "Filter: ${FILTER_STRING}"
        log_warn "You can check status manually: nomad node status -filter '${FILTER_STRING}'"
    fi
}

# Display installation summary
show_summary() {
    echo ""
    log_info "=========================================="
    log_info "Nomad Installation Summary"
    log_info "=========================================="
    
    if command -v nomad &> /dev/null; then
        NOMAD_VERSION=$(nomad version | head -n1 | awk '{print $2}')
        log_info "✓ Nomad: Installed (${NOMAD_VERSION})"
    else
        log_warn "✗ Nomad: Not found"
    fi
    
    if systemctl is-active --quiet nomad; then
        log_info "✓ Nomad Service: Running"
        
        # Check server status
        if nomad server members &>/dev/null 2>&1; then
            log_info "✓ Nomad Server: Active"
        else
            log_warn "✗ Nomad Server: Not responding (may still be initializing)"
        fi
        
        # Check node status using filter - verify it's ready and raw_exec driver is healthy
        FILTER_STRING='Status == "ready" and "raw_exec" in Drivers and Drivers.raw_exec.Healthy == true'
        FILTER_OUTPUT=$(nomad node status -filter "${FILTER_STRING}" 2>/dev/null || echo "")
        
        if [ -n "$FILTER_OUTPUT" ]; then
            NODE_COUNT=$(echo "$FILTER_OUTPUT" | grep -E "^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}" | wc -l | tr -d ' ')
            # Ensure NODE_COUNT is a number
            if ! [[ "$NODE_COUNT" =~ ^[0-9]+$ ]]; then
                NODE_COUNT=0
            fi
        else
            NODE_COUNT=0
        fi
        
        if [ "$NODE_COUNT" -gt 0 ]; then
            log_info "✓ Nomad Node: Ready (raw_exec driver healthy)"
        else
            # Check what the actual status is
            ACTUAL_STATUS=$(nomad node status 2>/dev/null | grep -E "^[a-f0-9]{8}-" | head -1 | awk '{print $2}' || echo "unknown")
            if [ "$ACTUAL_STATUS" = "ready" ]; then
                log_warn "✗ Nomad Node: Ready but raw_exec driver not healthy"
            else
                log_warn "✗ Nomad Node: Status is '${ACTUAL_STATUS}' (not ready)"
            fi
            log_warn "  Filter used: ${FILTER_STRING}"
        fi
    else
        log_warn "✗ Nomad Service: Not running"
    fi
    
    echo ""
    log_info "Configuration Files:"
    log_info "  Server: ${NOMAD_CONFIG_DIR}/server.hcl"
    if [ "$NOMAD_CLIENT_ENABLED" = "true" ] && [ "$NOMAD_SERVER_ENABLED" = "false" ]; then
        log_info "  Client: ${NOMAD_CONFIG_DIR}/client.hcl"
    fi
    log_info "  Data: ${NOMAD_DATA_DIR}"
    echo ""
    log_info "Access Points:"
    log_info "  HTTP API: http://localhost:4646"
    log_info "  RPC: localhost:4647"
    log_info "  Serf: localhost:4648"
    echo ""
    log_info "Useful Commands:"
    echo "  Check status: nomad server members"
    echo "  View nodes: nomad node status"
    echo "  View jobs: nomad job status"
    echo "  View logs: journalctl -u nomad -f"
    echo ""
    log_info "=========================================="
}

# Main installation function
main() {
    log_info "Starting Nomad installation process..."
    log_info "This script will install:"
    log_info "  - HashiCorp Nomad (Server and Agent)"
    echo ""
    
    check_privileges
    check_ubuntu_version
    update_system
    install_hashicorp_repo
    install_nomad
    create_nomad_directories
    configure_nomad_server
    configure_nomad_client
    start_nomad_service
    show_summary
    
    log_info "Installation completed!"
}

# Run main function
main "$@"

