# Percona Backup for MongoDB (PBM) Setup

This repository contains setup scripts for Percona Backup for MongoDB (PBM) with PMM Server 3, PMM Client 3, and MongoDB on Ubuntu, as well as a Docker Compose setup for testing.

## Setup Options

### Option 1: Ubuntu Installation (Recommended for Production)

Install and configure PMM Server 3, PMM Client 3, PBM, and MongoDB directly on Ubuntu.

#### Prerequisites

- Ubuntu 22.04 LTS or later
- Root or sudo access
- Internet connection

#### Quick Start

1. **Install all components:**
   ```bash
   sudo ./install-ubuntu.sh
   ```
   This installs:
   - PMM Server 3 (via Docker)
   - PMM Client 3
   - Percona Server for MongoDB
   - Percona Backup for MongoDB (PBM)

2. **Configure everything:**
   ```bash
   sudo ./configure-ubuntu.sh
   ```
   This configures:
   - PMM Client connection to PMM Server
   - MongoDB replica set initialization
   - PBM storage and agent setup
   - MongoDB monitoring in PMM

3. **Access PMM Server UI:**
   - If running locally: `https://localhost:443`
   - If running on remote server, set up SSH port forwarding:
     ```bash
     ssh -N -L 8443:localhost:443 user@remote-server
     ```
     Then access: `https://localhost:8443`
   - Username: `admin`
   - Password: (set during PMM Server installation)

#### Architecture (Ubuntu Setup)

- **PMM Server 3**: Running in Docker container on port 443 (HTTPS)
- **PMM Client 3**: Installed as system package
- **MongoDB**: Percona Server for MongoDB 8.0 running as systemd service
- **PBM**: Percona Backup for MongoDB with filesystem storage at `/backups`
- **Replica Set**: MongoDB configured as single-node replica set (rs0)

### Option 2: Docker Compose Setup (For Testing)

This setup allows you to test Percona Backup for MongoDB (PBM) using Docker Compose.

#### Prerequisites

- Docker and Docker Compose installed
- Basic knowledge of MongoDB and PBM

#### Quick Start

1. **Start the containers:**
   ```bash
   docker compose up -d
   ```

2. **Run the test script to initialize and verify setup:**
   ```bash
   chmod +x test-pbm.sh
   ./test-pbm.sh
   ```

#### Architecture (Docker Setup)

- **MongoDB**: Percona Server MongoDB 7.0 running as a single-node replica set (rs0)
- **PBM**: Percona Backup for MongoDB 2.12.0 with filesystem storage

## Ubuntu Setup Details

### Installation Script (`install-ubuntu.sh`)

The installation script is idempotent - it won't reinstall components that are already installed. It will:

- Install Docker from official repository
- Install PMM Server 3 via Docker
- Install Percona repository
- Install PMM Client 3
- Install Percona Server for MongoDB 8.0
- Configure MongoDB with replica set enabled
- Install Percona Backup for MongoDB (PBM)

### Configuration Script (`configure-ubuntu.sh`)

The configuration script sets up:

- PMM Client connection to PMM Server
- MongoDB user for PMM monitoring
- MongoDB replica set initialization
- PBM storage configuration
- PBM agent as systemd service

**Note:** You'll be prompted for:
- PMM Server URL and admin password
- MongoDB admin credentials (if authentication is enabled)

### SSH Port Forwarding for PMM Server

If PMM Server is running on a remote server, add this to your `~/.ssh/config`:

```
Host pbm-test-01
  Hostname pbm-test-01.tp.int.percona.com
  User peter.addo
  LocalForward 8443 127.0.0.1:443
```

Then connect with:
```bash
ssh pbm-test-01
```

And access PMM at: `https://localhost:8443`

## Testing Workflow

### 1. Create Test Data

```bash
# Connect to MongoDB and create some test data
docker exec -it pbm-mongo mongosh

# In mongosh:
use test
db.products.insertMany([
  { name: "Product 1", price: 100 },
  { name: "Product 2", price: 200 },
  { name: "Product 3", price: 300 }
])
db.products.find()
```

### 2. Create a Backup

```bash
# Create a backup
docker exec pbm pbm backup

# Check backup status
docker exec pbm pbm status

# List all backups
docker exec pbm pbm list
```

### 3. Add More Data (to test restore)

```bash
docker exec -it pbm-mongo mongosh

# In mongosh:
use test
db.products.insertOne({ name: "Product 4", price: 400 })
db.products.find()
```

### 4. Restore from Backup

```bash
# List backups to get the backup name
docker exec pbm pbm list

# Restore from a specific backup (replace BACKUP_NAME with actual backup name)
docker exec pbm pbm restore BACKUP_NAME

# Note: Restore will stop MongoDB, restore data, and restart it
```

### 5. Verify Restore

```bash
docker exec -it pbm-mongo mongosh

# In mongosh:
use test
db.products.find()
# Product 4 should not be present if restore was successful
```

## Useful Commands

### PBM Commands

**For Ubuntu setup:**
```bash
# Check PBM status
export PBM_MONGODB_URI="mongodb://localhost:27017/admin?replicaSet=rs0"
pbm status

# List backups
pbm list

# Create a backup
pbm backup

# Show backup details
pbm describe-backup <backup-name>

# Create backup with description
pbm backup --description "Test backup"

# Check PBM configuration
pbm config

# Restore from backup
pbm restore <backup-name>
```

**For Docker setup:**
```bash
# Check PBM status
docker exec pbm pbm status

# List backups
docker exec pbm pbm list

# Show backup details
docker exec pbm pbm describe-backup <backup-name>

# Create backup with description
docker exec pbm pbm backup --description "Test backup"

# Check PBM configuration
docker exec pbm pbm config
```

### MongoDB Commands

**For Ubuntu setup:**
```bash
# Connect to MongoDB shell
mongosh

# Or with authentication
mongosh "mongodb://username:password@localhost:27017/admin"

# Check replica set status
mongosh --eval "rs.status()"

# View databases
mongosh --eval "show dbs"

# Check MongoDB service status
systemctl status mongod
```

**For Docker setup:**
```bash
# Connect to MongoDB shell
docker exec -it pbm-mongo mongosh

# Check replica set status
docker exec pbm-mongo mongosh --eval "rs.status()"

# View databases
docker exec pbm-mongo mongosh --eval "show dbs"
```

### Docker Commands

```bash
# View logs
docker compose logs -f pbm
docker compose logs -f mongo

# Stop containers
docker compose down

# Stop and remove volumes (WARNING: deletes all data)
docker compose down -v

# Restart containers
docker compose restart
```

## Configuration Files

### Ubuntu Setup Files

- `install-ubuntu.sh`: Installation script for PMM Server 3, PMM Client 3, PBM, and MongoDB
- `configure-ubuntu.sh`: Configuration script for PMM Client, MongoDB replica set, and PBM
- `/etc/mongod.conf`: MongoDB configuration file (replica set configured here)
- `/etc/pbm/pbm-config.yaml`: PBM storage configuration
- `/etc/systemd/system/pbm-agent.service`: PBM agent systemd service

### Docker Setup Files

- `compose.yml`: Docker Compose configuration
- `pbm-config.yaml`: PBM storage configuration (filesystem)
- `pbm-entrypoint.sh`: PBM container entrypoint script
- `mongo-init.js`: MongoDB replica set initialization script

## Storage

### Ubuntu Setup

Backups are stored at `/backups` by default.

To access backup files:
```bash
sudo ls -la /backups
```

To change backup location, edit `/etc/pbm/pbm-config.yaml` and restart PBM agent:
```bash
sudo systemctl restart pbm-agent
```

### Docker Setup

Backups are stored in a Docker volume `pbm_backups` mounted at `/backups` in the PBM container.

To access backup files directly:
```bash
docker exec -it pbm ls -la /backups
```

## Troubleshooting

### Ubuntu Setup Issues

#### MongoDB Not Starting

1. Check MongoDB service status:
   ```bash
   sudo systemctl status mongod
   ```

2. Check MongoDB logs:
   ```bash
   sudo journalctl -u mongod -n 50
   ```

3. Verify config file permissions:
   ```bash
   sudo chmod 644 /etc/mongod.conf
   sudo chown root:root /etc/mongod.conf
   ```

#### Replica Set Not Initialized

If the replica set is not initialized, run:
```bash
mongosh admin
rs.initiate({_id: 'rs0', members: [{_id: 0, host: 'localhost:27017'}]})
```

#### PBM Agent Not Starting

1. Check PBM agent status:
   ```bash
   sudo systemctl status pbm-agent
   ```

2. Check PBM agent logs:
   ```bash
   sudo journalctl -u pbm-agent -n 50
   ```

3. Verify user exists:
   ```bash
   id mongodb
   # If user doesn't exist, create it:
   sudo useradd -r -s /bin/false -d /var/lib/mongodb mongodb
   ```

#### PBM Not Connecting

1. Check if MongoDB is running: `systemctl is-active mongod`
2. Verify replica set is initialized: `mongosh --eval "rs.status()"`
3. Check PBM connection:
   ```bash
   export PBM_MONGODB_URI="mongodb://localhost:27017/admin?replicaSet=rs0"
   pbm status
   ```

#### Backup Fails

1. Check PBM status: `pbm status`
2. Verify storage path is writable: `sudo ls -la /backups`
3. Check PBM agent logs: `sudo journalctl -u pbm-agent -f`

### Docker Setup Issues

#### Replica Set Not Initialized

If the replica set is not initialized, run:
```bash
docker exec pbm-mongo mongosh --eval "rs.initiate({_id: 'rs0', members: [{_id: 0, host: 'mongo:27017'}]})"
```

#### PBM Not Connecting

1. Check if MongoDB is running: `docker ps | grep mongo`
2. Check MongoDB logs: `docker compose logs mongo`
3. Check PBM logs: `docker compose logs pbm`
4. Verify connection string in `compose.yml`: `PBM_MONGODB_URI`

#### Backup Fails

1. Check PBM status: `docker exec pbm pbm status`
2. Verify storage path is writable: `docker exec pbm ls -la /backups`
3. Check PBM logs: `docker compose logs pbm`

## Monitoring

### PMM Server

Access PMM Server UI to monitor MongoDB and PBM:
- Local: `https://localhost:443`
- Remote (with port forwarding): `https://localhost:8443`
- Username: `admin`

### PBM Exporter (Docker Setup Only)

PBM Exporter is available on port 10000:
```bash
curl http://localhost:10000/metrics
```

## Clean Up

### Ubuntu Setup

To remove installed components:

1. **Stop and disable services:**
   ```bash
   sudo systemctl stop pbm-agent
   sudo systemctl disable pbm-agent
   sudo systemctl stop mongod
   ```

2. **Remove packages:**
   ```bash
   sudo apt-get remove --purge pmm-client percona-backup-mongodb percona-server-mongodb
   ```

3. **Remove PMM Server:**
   ```bash
   docker stop pmm-server
   docker rm pmm-server
   ```

4. **Remove backup data (optional):**
   ```bash
   sudo rm -rf /backups
   ```

### Docker Setup

To completely remove everything:
```bash
docker compose down -v
```

This will remove containers, networks, and volumes (including all backups and MongoDB data).

