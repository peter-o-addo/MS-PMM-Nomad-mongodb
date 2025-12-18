#!/bin/bash
set -e

# Colors for output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo -e "${BLUE}=== Percona PBM Testing Script ===${NC}\n"

# Check if containers are running
if ! docker ps | grep -q pbm-mongo; then
    echo -e "${YELLOW}MongoDB container is not running. Starting containers...${NC}"
    docker compose up -d
    echo -e "${YELLOW}Waiting for MongoDB to be ready...${NC}"
    sleep 10
fi

# Initialize replica set if not already initialized
echo -e "${BLUE}Checking replica set status...${NC}"

# Check if replica set is initialized and has a primary
RS_INIT=$(docker exec pbm-mongo mongosh --quiet --eval "try { rs.status().ok } catch(e) { 0 }" 2>/dev/null || echo "0")
RS_PRIMARY=$(docker exec pbm-mongo mongosh --quiet --eval "try { rs.isMaster().ismaster } catch(e) { false }" 2>/dev/null || echo "false")

if [ "$RS_INIT" != "1" ] || [ "$RS_PRIMARY" != "true" ]; then
    if [ "$RS_INIT" = "1" ]; then
        echo -e "${YELLOW}Replica set initialized but no primary yet. Waiting...${NC}"
    else
        echo -e "${YELLOW}Initializing replica set...${NC}"
        docker exec pbm-mongo mongosh --quiet --eval "
        try {
            rs.initiate({
                _id: 'rs0',
                members: [{ _id: 0, host: 'mongo:27017' }]
            })
        } catch(e) {
            if (e.message.includes('already initialized')) {
                print('Replica set already initialized')
            } else {
                throw e
            }
        }
        " 2>/dev/null || true
    fi
    
    echo -e "${YELLOW}Waiting for primary to be elected...${NC}"
    MAX_WAIT=30
    WAITED=0
    while [ $WAITED -lt $MAX_WAIT ]; do
        RS_PRIMARY=$(docker exec pbm-mongo mongosh --quiet --eval "try { rs.isMaster().ismaster } catch(e) { false }" 2>/dev/null || echo "false")
        if [ "$RS_PRIMARY" = "true" ]; then
            echo -e "${GREEN}Primary elected!${NC}"
            break
        fi
        sleep 2
        WAITED=$((WAITED + 2))
        echo -n "."
    done
    echo ""
    
    if [ "$RS_PRIMARY" != "true" ]; then
        echo -e "${YELLOW}Warning: Primary not elected after ${MAX_WAIT}s. Continuing anyway...${NC}"
    fi
else
    echo -e "${GREEN}Replica set is ready with primary${NC}"
fi

# Wait for PBM to be ready
echo -e "${BLUE}Waiting for PBM to be ready...${NC}"
sleep 5

# Test PBM connection
echo -e "${BLUE}Testing PBM connection...${NC}"
docker exec pbm pbm status || echo -e "${YELLOW}PBM might not be fully ready yet${NC}"

echo -e "\n${GREEN}=== Available PBM Commands ===${NC}"
echo -e "${BLUE}1. Create a backup:${NC}"
echo "   docker exec pbm pbm backup"
echo ""
echo -e "${BLUE}2. List backups:${NC}"
echo "   docker exec pbm pbm list"
echo ""
echo -e "${BLUE}3. Check PBM status:${NC}"
echo "   docker exec pbm pbm status"
echo ""
echo -e "${BLUE}4. Restore from backup:${NC}"
echo "   docker exec pbm pbm restore <backup-name>"
echo ""
echo -e "${BLUE}5. Create test data in MongoDB:${NC}"
echo "   docker exec pbm-mongo mongosh --eval \"use test; db.test.insertOne({name: 'test', value: 123})\""
echo ""
echo -e "${GREEN}Setup complete! You can now test PBM backups and restores.${NC}"

