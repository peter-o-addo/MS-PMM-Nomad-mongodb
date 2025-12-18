#!/bin/bash

###############################################################################
# Installation Script for PMM Server 3, PMM Client 3, PBM, and MongoDB
# on Ubuntu 22.04 LTS or later
###############################################################################

set -e  # Exit on error
set -u  # Exit on undefined variable

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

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
    if [ "$VERSION" -lt 22 ]; then
        log_warn "Ubuntu 22.04 LTS or later is recommended for PMM 3"
    fi
}

# Update system packages
update_system() {
    log_info "Updating package lists..."
    apt-get update -qq
    log_info "Installing required dependencies..."
    apt-get install -y ca-certificates curl gnupg lsb-release wget
}

# Install Docker if not present
install_docker() {
    if command -v docker &> /dev/null; then
        log_info "Docker is already installed: $(docker --version)"
        return
    fi
    
    log_info "Installing Docker from official repository..."
    
    # Add Docker's official GPG key
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
    
    # Set up Docker repository
    . /etc/os-release
    echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
      $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
      tee /etc/apt/sources.list.d/docker.list > /dev/null
    
    # Update package index
    apt-get update -qq
    
    # Install Docker Engine, CLI, and Docker Compose plugin
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    
    log_info "Starting and enabling Docker service..."
    systemctl enable docker
    systemctl start docker
    
    # Wait for Docker to be ready
    sleep 3
    
    if ! docker ps &> /dev/null; then
        log_error "Docker installation failed or Docker daemon is not running"
        exit 1
    fi
    
    log_info "Docker installed successfully: $(docker --version)"
    log_info "Docker Compose plugin installed: $(docker compose version)"
}

# Install PMM Server 3
install_pmm_server() {
    log_info "Installing PMM Server 3..."
    
    if docker ps -a | grep -q pmm-server; then
        log_warn "PMM Server container already exists. Skipping installation."
        log_info "To reinstall, remove the existing container first:"
        log_info "  docker stop pmm-server && docker rm pmm-server"
        return
    fi
    
    # Download and run PMM Server installation script
    curl -fsSL https://www.percona.com/get/pmm | /bin/bash
    
    if docker ps | grep -q pmm-server; then
        log_info "PMM Server installed and running successfully"
        log_info "PMM Server UI should be available at: http://localhost:80"
    else
        log_error "PMM Server installation may have failed. Check Docker logs."
    fi
}

# Install Percona repository
install_percona_repo() {
    log_info "Installing Percona repository..."
    
    if [ -f /etc/apt/sources.list.d/percona-release.list ]; then
        log_info "Percona repository already configured"
        return
    fi
    
    wget -q https://repo.percona.com/apt/percona-release_latest.generic_all.deb -O /tmp/percona-release_latest.generic_all.deb
    dpkg -i /tmp/percona-release_latest.generic_all.deb
    rm -f /tmp/percona-release_latest.generic_all.deb
    
    log_info "Percona repository installed successfully"
}

# Install PMM Client 3
install_pmm_client() {
    log_info "Installing PMM Client 3..."
    
    if command -v pmm-admin &> /dev/null; then
        log_info "PMM Client is already installed: $(pmm-admin --version 2>/dev/null || echo 'installed')"
        return
    fi
    
    percona-release enable pmm3-client
    apt-get update -qq
    apt-get install -y pmm-client
    
    if command -v pmm-admin &> /dev/null; then
        log_info "PMM Client installed successfully"
    else
        log_error "PMM Client installation failed"
        exit 1
    fi
}

# Install MongoDB (Percona Server for MongoDB)
install_mongodb() {
    log_info "Installing Percona Server for MongoDB..."
    
    if command -v mongod &> /dev/null; then
        log_info "MongoDB is already installed: $(mongod --version | head -n1)"
        return
    fi
    
    percona-release enable psmdb-80 release
    apt-get update -qq
    apt-get install -y percona-server-mongodb
    
    log_info "Starting and enabling MongoDB service..."
    systemctl enable mongod
    systemctl start mongod
    
    # Wait for MongoDB to start
    sleep 5
    
    if systemctl is-active --quiet mongod; then
        log_info "MongoDB installed and running successfully"
    else
        log_error "MongoDB service failed to start. Check logs: journalctl -u mongod"
        exit 1
    fi
}

# Install PBM (Percona Backup for MongoDB)
install_pbm() {
    log_info "Installing Percona Backup for MongoDB (PBM)..."
    
    if command -v pbm &> /dev/null; then
        log_info "PBM is already installed: $(pbm version 2>/dev/null || echo 'installed')"
        return
    fi
    
    percona-release enable pbm release
    apt-get update -qq
    apt-get install -y percona-backup-mongodb
    
    if command -v pbm &> /dev/null; then
        log_info "PBM installed successfully"
    else
        log_error "PBM installation failed"
        exit 1
    fi
}

# Display installation summary
show_summary() {
    echo ""
    log_info "=========================================="
    log_info "Installation Summary"
    log_info "=========================================="
    
    if docker ps | grep -q pmm-server; then
        log_info "✓ PMM Server 3: Installed and running"
        log_info "  Access at: http://localhost:80"
    else
        log_warn "✗ PMM Server 3: Not running (check with: docker ps -a | grep pmm-server)"
    fi
    
    if command -v pmm-admin &> /dev/null; then
        log_info "✓ PMM Client 3: Installed"
    else
        log_warn "✗ PMM Client 3: Not found"
    fi
    
    if command -v mongod &> /dev/null; then
        log_info "✓ MongoDB: Installed"
        if systemctl is-active --quiet mongod; then
            log_info "  Status: Running"
        else
            log_warn "  Status: Not running"
        fi
    else
        log_warn "✗ MongoDB: Not found"
    fi
    
    if command -v pbm &> /dev/null; then
        log_info "✓ PBM: Installed"
    else
        log_warn "✗ PBM: Not found"
    fi
    
    echo ""
    log_info "Next Steps:"
    echo "  1. Configure PMM Client to connect to PMM Server:"
    echo "     pmm-admin config --server-insecure-tls --server-url=https://admin:<password>@<pmm-server-ip>:443"
    echo ""
    echo "  2. Add MongoDB to PMM monitoring:"
    echo "     pmm-admin add mongodb --username=<mongo-user> --password=<mongo-password>"
    echo ""
    echo "  3. Configure PBM:"
    echo "     pbm config --set storage.type=filesystem --set storage.filesystem.path=/backups"
    echo ""
    log_info "=========================================="
}

# Main installation function
main() {
    log_info "Starting installation process..."
    log_info "This script will install:"
    log_info "  - PMM Server 3"
    log_info "  - PMM Client 3"
    log_info "  - Percona Backup for MongoDB (PBM)"
    log_info "  - Percona Server for MongoDB"
    echo ""
    
    check_privileges
    check_ubuntu_version
    update_system
    install_docker
    install_pmm_server
    install_percona_repo
    install_pmm_client
    install_mongodb
    install_pbm
    show_summary
    
    log_info "Installation completed!"
}

# Run main function
main "$@"

