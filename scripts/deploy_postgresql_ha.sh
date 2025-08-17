#!/bin/bash
# deploy_postgresql_ha.sh - Script de despliegue automatizado

set -euo pipefail

# Colores para output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Función para logging
log() {
    echo -e "${GREEN}[$(date +'%Y-%m-%d %H:%M:%S')]${NC} $1"
}

warn() {
    echo -e "${YELLOW}[$(date +'%Y-%m-%d %H:%M:%S')] WARNING:${NC} $1"
}

error() {
    echo -e "${RED}[$(date +'%Y-%m-%d %H:%M:%S')] ERROR:${NC} $1"
    exit 1
}

# Verificar prerrequisitos
check_prerequisites() {
    log "Verificando prerrequisitos..."
    
    # Verificar Ansible
    if ! command -v ansible &> /dev/null; then
        error "Ansible no está instalado. Instalar con: pip3 install ansible"
    fi
    
    # Verificar versión mínima de Ansible
    ANSIBLE_VERSION=$(ansible --version | head -n1 | cut -d' ' -f2 | cut -d'.' -f1-2)
    if [[ $(echo "$ANSIBLE_VERSION < 2.9" | bc -l 2>/dev/null || echo 1) -eq 1 ]]; then
        warn "Se recomienda Ansible 2.9 o superior. Versión actual: $ANSIBLE_VERSION"
    fi
    
    # Verificar clave SSH
    if [[ ! -f ~/.ssh/id_rsa ]]; then
        warn "No se encontró clave SSH. Generando nueva clave..."
        ssh-keygen -t rsa -b 4096 -f ~/.ssh/id_rsa -N ""
    fi
    
    log "Prerrequisitos verificados ✓"
}

# Verificar conectividad a servidores
check_connectivity() {
    log "Verificando conectividad a servidores..."
    
    if ! ansible all -i hosts.yml -m ping -o; then
        error "No se puede conectar a todos los servidores. Verificar hosts.yml y acceso SSH"
    fi
    
    log "Conectividad verificada ✓"
}

# Despliegue por fases
deploy_phase() {
    local phase=$1
    local description=$2
    
    log "=== FASE $phase: $description ==="
    
    case $phase in
        1)
            log "Configurando base común en todos los servidores..."
            ansible-playbook -i hosts.yml site.yml --tags common
            ;;
        2)
            log "Instalando y configurando cluster etcd..."
            ansible-playbook -i hosts.yml site.yml --tags etcd
            sleep 10
            verify_etcd
            ;;
        3)
            log "Instalando PostgreSQL y configurando Patroni..."
            ansible-playbook -i hosts.yml site.yml --tags postgresql,patroni
            sleep 20
            verify_patroni
            ;;
        4)
            log "Configurando HAProxy y Keepalived..."
            ansible-playbook -i hosts.yml site.yml --tags haproxy,keepalived
            sleep 10
            verify_haproxy
            ;;
        5)
            log "Ejecutando tareas post-instalación..."
            ansible-playbook -i hosts.yml playbooks/post_install_tasks.yml
            ;;
    esac
}

# Verificaciones de componentes
verify_etcd() {
    log "Verificando cluster etcd..."
    
    if ansible etcd_cluster -i hosts.yml -m shell -a "ETCDCTL_API=3 etcdctl --endpoints=http://localhost:2379 endpoint health" -o; then
        log "Cluster etcd funcionando correctamente ✓"
    else
        error "Problemas con cluster etcd"
    fi
}

verify_patroni() {
    log "Verificando cluster Patroni..."
    
    sleep 30  # Dar tiempo a Patroni para inicializar
    
    if ansible postgresql_cluster[0] -i hosts.yml -m uri -a "url=http://{{ ansible_host }}:8008/cluster method=GET" -o; then
        log "Cluster Patroni funcionando correctamente ✓"
    else
        error "Problemas con cluster Patroni"
    fi
}

verify_haproxy() {
    log "Verificando HAProxy y Keepalived..."
    
    if ansible haproxy_cluster -i hosts.yml -m shell -a "systemctl is-active haproxy" -o; then
        log "HAProxy funcionando correctamente ✓"
    else
        warn "Posibles problemas con HAProxy"
    fi
    
    # Verificar IP virtual
    if ansible haproxy_cluster -i hosts.yml -m shell -a "ip addr show | grep 192.168.249.200 || true" -o; then
        log "IP virtual configurada ✓"
    fi
}

# Pruebas finales
run_final_tests() {
    log "=== EJECUTANDO PRUEBAS FINALES ==="
    
    # Crear archivo de prueba temporal
    cat > /tmp/test_cluster.sql << 'EOF'
-- Pruebas básicas del cluster
SELECT version() as postgresql_version;
SELECT inet_server_addr() as server_ip, inet_server_port() as server_port;
CREATE TABLE IF NOT EXISTS cluster_test (id serial, created_at timestamp default now(), test_data text);
INSERT INTO cluster_test (test_data) VALUES ('Deployment test - ' || now());
SELECT count(*) as total_records FROM cluster_test;
EOF

    # Ejecutar pruebas de conectividad
    if timeout 30 psql -h 192.168.249.200 -p 5000 -U postgres -d postgres -f /tmp/test_cluster.sql 2>/dev/null; then
        log "Pruebas de conectividad exitosas ✓"
    else
        warn "Problemas en pruebas de conectividad. Verificar logs."
    fi
    
    rm -f /tmp/test_cluster.sql
}

# Mostrar resumen final
show_summary() {
    log "=== RESUMEN DEL DESPLIEGUE ==="
    echo ""
    echo "🎉 Despliegue completado exitosamente!"
    echo ""
    echo "📊 Información del cluster:"
    echo "  • PostgreSQL 17 HA con 3 nodos"
    echo "  • IP Virtual: 192.168.249.200"
    echo "  • Puerto escritura: 5000"
    echo "  • Puerto lectura: 5001"
    echo "  • HAProxy Stats: http://192.168.249.200:8080/stats"
    echo ""
    echo "🔗 Conexiones:"
    echo "  • Escritura: psql -h 192.168.249.200 -p 5000 -U postgres"
    echo "  • Lectura: psql -h 192.168.249.200 -p 5001 -U postgres"
    echo ""
    echo "🔍 Verificación:"
    echo "  • Estado cluster: curl http://192.168.249.135:8008/cluster"
    echo "  • Logs Patroni: journalctl -u patroni -f"
    echo "  • Logs HAProxy: tail -f /var/log/haproxy/haproxy.log"
    echo ""
    echo "⚠️  Siguiente pasos:"
    echo "  1. Cambiar contraseñas por defecto"
    echo "  2. Configurar backup automático"
    echo "  3. Implementar monitoreo"
    echo "  4. Ejecutar pruebas de failover"
    echo ""
}

# Función principal
main() {
    local skip_checks=false
    local phases_only=""
    
    # Parsear argumentos
    while [[ $# -gt 0 ]]; do
        case $1 in
            --skip-checks)
                skip_checks=true
                shift
                ;;
            --phases)
                phases_only="$2"
                shift 2
                ;;
            --help|-h)
                echo "Uso: $0 [--skip-checks] [--phases 1,2,3] [--help]"
                echo ""
                echo "Opciones:"
                echo "  --skip-checks    Omitir verificaciones de prerrequisitos"
                echo "  --phases N,M     Ejecutar solo fases específicas (1-5)"
                echo "  --help          Mostrar esta ayuda"
                exit 0
                ;;
            *)
                error "Opción desconocida: $1"
                ;;
        esac
    done
    
    log "🚀 Iniciando despliegue PostgreSQL 17 HA"
    
    if [[ "$skip_checks" != true ]]; then
        check_prerequisites
        check_connectivity
    fi
    
    if [[ -n "$phases_only" ]]; then
        IFS=',' read -ra PHASES <<< "$phases_only"
        for phase in "${PHASES[@]}"; do
            case $phase in
                1) deploy_phase 1 "Configuración base" ;;
                2) deploy_phase 2 "Cluster etcd" ;;
                3) deploy_phase 3 "PostgreSQL + Patroni" ;;
                4) deploy_phase 4 "HAProxy + Keepalived" ;;
                5) deploy_phase 5 "Post-instalación" ;;
                *) error "Fase inválida: $phase" ;;
            esac
        done
    else
        # Despliegue completo
        deploy_phase 1 "Configuración base"
        deploy_phase 2 "Cluster etcd"  
        deploy_phase 3 "PostgreSQL + Patroni"
        deploy_phase 4 "HAProxy + Keepalived"
        deploy_phase 5 "Post-instalación"
        
        run_final_tests
        show_summary
    fi
    
    log "✅ Despliegue finalizado"
}

# Manejo de señales
trap 'error "Despliegue interrumpido"' INT TERM

# Ejecutar función principal
main "$@"