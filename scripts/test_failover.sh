#!/bin/bash
echo "=== Testing PostgreSQL HA Cluster ==="

VIP="192.168.249.200"
PRIMARY_PORT="5000"
REPLICA_PORT="5001"

echo "1. Testing connection to primary (write operations):"
psql -h $VIP -p $PRIMARY_PORT -U appuser -d testdb -c "CREATE TABLE IF NOT EXISTS test_table (id serial, created_at timestamp default now()); INSERT INTO test_table DEFAULT VALUES; SELECT * FROM test_table ORDER BY id DESC LIMIT 5;"

echo -e "\n2. Testing connection to replica (read operations):"
psql -h $VIP -p $REPLICA_PORT -U appuser -d testdb -c "SELECT count(*) as total_records FROM test_table; SELECT inet_server_addr() as replica_server;"

echo -e "\n3. Cluster status via Patroni API:"
for node in 192.168.249.135 192.168.249.136 192.168.249.137; do
    echo "Node $node:"
    curl -s http://$node:8008/cluster | python3 -m json.tool
    echo ""
done

echo -e "\n4. HAProxy stats:"
echo "Primary backend status:"
curl -s -u admin:admin123 "http://192.168.249.138:8080/stats;csv" | grep pgsql_primary | head -5

echo -e "\nReplica backend status:"  
curl -s -u admin:admin123 "http://192.168.249.138:8080/stats;csv" | grep pgsql_replica | head -5
echo -e "\n=== Test Completed ==="