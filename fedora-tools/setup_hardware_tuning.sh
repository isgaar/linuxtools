#!/usr/bin/env bash
# ==============================================================================
# Ajuste fino de Fedora para el hardware del host
# ==============================================================================
# Perfil de referencia (medido en el equipo):
#   - HP Pavilion Laptop 15-eh0xxx (placa 87C5, BIOS F.32)
#   - AMD Ryzen 5 4500U (Zen 2 / Renoir, 6C/6T, 15 W) + Radeon Vega (VCN 2.0)
#   - ~19 GiB de RAM, NVMe WD PC SN740 512 GB, Btrfs con zstd:1
#   - Intel Wi-Fi 6 AX200 + Bluetooth, Fedora KDE con tuned + tuned-ppd
#
# Módulos (todos con copia de seguridad y reversión):
#   --vaapi   Decodificación por hardware H.264/HEVC/VC-1 en VCN 2.0
#             (mesa-va-drivers-freeworld de RPM Fusion). Mesa de Fedora solo
#             expone MPEG-2, VP9 y JPEG por motivos de patentes.
#   --memory  zram con zstd dimensionado a RAM/2 y sysctl propios de zram
#             (swappiness 180, page-cluster 0, watermarks), en lugar de los
#             valores de servidor que impone throughput-performance.
#   --power   Perfil tuned "balanced" (tuned-ppd cambia solo a
#             balanced-battery al desenchufar) y nmi_watchdog desactivado.
#   --fstab   noatime en los subvolúmenes Btrfs para evitar escrituras de
#             metadatos CoW en cada lectura.
#   --services  Desactiva servicios que no aplican a este hardware (agentes de
#             VM, demonios solo para Intel, restos del live, LVM/RAID/iSCSI,
#             ModemManager, rsyslog, fstrim) y cambia mcelog por rasdaemon.
#             Cada uno se comprueba antes; se registra lo desactivado.
#
# Sin módulo: cpufreq. La BIOS de HP no publica el objeto ACPI _CPC, así que
# amd_pstate no puede cargar y el equipo usa acpi-cpufreq. No hay parámetro de
# kernel que lo arregle; solo una BIOS con CPPC.
# ==============================================================================

set -eo pipefail

BOLD='\033[1m'
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
RESET='\033[0m'

log_info()    { echo -e "${BLUE}${BOLD}[INFO]${RESET} $1"; }
log_success() { echo -e "${GREEN}${BOLD}[OK]${RESET} $1"; }
log_warn()    { echo -e "${YELLOW}${BOLD}[AVISO]${RESET} $1"; }
log_error()   { echo -e "${RED}${BOLD}[ERROR]${RESET} $1" >&2; }
log_step()    { echo -e "\n${CYAN}${BOLD}==>${RESET} ${BOLD}$1${RESET}"; }

STATE_DIR="/var/lib/linuxtools/hardware-tuning"
ZRAM_CONF="/etc/systemd/zram-generator.conf"
SYSCTL_ZRAM="/etc/sysctl.d/90-linuxtools-zram.conf"
SYSCTL_LAPTOP="/etc/sysctl.d/90-linuxtools-laptop.conf"
FSTAB="/etc/fstab"

ASSUME_YES=false

SUDO=""
if [ "$EUID" -ne 0 ]; then
    SUDO="sudo"
fi

confirm() {
    local prompt="$1"
    if [ "$ASSUME_YES" = true ]; then
        return 0
    fi
    local reply
    read -r -p "$prompt [s/N]: " reply
    [[ "$reply" =~ ^[sSyY]$ ]]
}

read_dmi() {
    cat "/sys/class/dmi/id/$1" 2>/dev/null || echo "desconocido"
}

check_fedora() {
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" != "fedora" && "${ID_LIKE:-}" != *"fedora"* ]]; then
        log_error "Este script es para Fedora. Detectado: ${PRETTY_NAME:-desconocido}."
        exit 1
    fi
}

# Los valores están medidos para este portátil; en otro equipo se avisa antes
# de seguir porque los ajustes podrían no ser los adecuados.
check_hardware() {
    local product cpu
    product=$(read_dmi product_name)
    cpu=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ *//')

    if [[ "$product" == *"Pavilion Laptop 15-eh0"* && "$cpu" == *"Ryzen 5 4500U"* ]]; then
        return 0
    fi

    log_warn "Este script está calibrado para HP Pavilion 15-eh0 + Ryzen 5 4500U."
    log_warn "Detectado: $product / $cpu"
    if ! confirm "¿Aplicar los ajustes de todos modos?"; then
        exit 1
    fi
}

prepare_state_dir() {
    $SUDO mkdir -p "$STATE_DIR"
}

# Guarda el original solo la primera vez para que repetir el script no
# sobrescriba la copia buena con una ya modificada.
backup_once() {
    local src="$1" name="$2"
    if $SUDO test -e "$STATE_DIR/$name" || $SUDO test -e "$STATE_DIR/$name.absent"; then
        return 0
    fi
    if [ -e "$src" ]; then
        $SUDO cp -a "$src" "$STATE_DIR/$name"
    else
        $SUDO touch "$STATE_DIR/$name.absent"
    fi
}

restore_backup() {
    local dest="$1" name="$2"
    if $SUDO test -e "$STATE_DIR/$name"; then
        $SUDO cp -a "$STATE_DIR/$name" "$dest"
        $SUDO rm -f "$STATE_DIR/$name"
        return 0
    fi
    if $SUDO test -e "$STATE_DIR/$name.absent"; then
        $SUDO rm -f "$dest" "$STATE_DIR/$name.absent"
        return 0
    fi
    return 1
}

# ------------------------------------------------------------------------------
# Diagnóstico
# ------------------------------------------------------------------------------
vaapi_has_h264() {
    command -v vainfo >/dev/null 2>&1 && vainfo 2>/dev/null | grep -q 'VAProfileH264'
}

show_status() {
    log_step "Hardware detectado"
    echo "  Equipo : $(read_dmi sys_vendor) $(read_dmi product_name) (placa $(read_dmi board_name), BIOS $(read_dmi bios_version))"
    echo "  CPU    : $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ *//')"
    echo "  RAM    : $(free -h | awk '/^Mem:/ {print $2}')"
    echo "  Kernel : $(uname -r)"

    log_step "CPU / energía"
    local driver governor profile
    driver=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null || echo "?")
    governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo "?")
    profile=$(tuned-adm active 2>/dev/null | sed 's/.*: //' || echo "?")
    echo "  Driver cpufreq : $driver (gobernador: $governor)"
    if [ "$driver" = "acpi-cpufreq" ]; then
        echo "                   amd_pstate no disponible: la BIOS no expone ACPI _CPC."
    fi
    echo "  Perfil tuned   : $profile"
    echo "  nmi_watchdog   : $(cat /proc/sys/kernel/nmi_watchdog)"

    log_step "Memoria / swap"
    echo "  zram algoritmo : $(sed 's/.*\[\(.*\)\].*/\1/' /sys/block/zram0/comp_algorithm 2>/dev/null || echo 'sin zram')"
    echo "  zram tamaño    : $(lsblk -dno SIZE /dev/zram0 | tr -d " " 2>/dev/null || echo '-')"
    echo "  swappiness     : $(cat /proc/sys/vm/swappiness)"
    echo "  page-cluster   : $(cat /proc/sys/vm/page-cluster)"
    swapon --show --noheadings | sed 's/^/  swap           : /'

    log_step "Vídeo (VA-API)"
    if vaapi_has_h264; then
        echo "  H.264/HEVC por hardware: activo"
    else
        echo "  H.264/HEVC por hardware: NO (solo MPEG-2/VP9/JPEG)"
    fi

    log_step "Almacenamiento"
    findmnt -t btrfs -lno TARGET,OPTIONS | sed 's/^/  /'
    echo "  Planificador NVMe: $(cat /sys/block/nvme0n1/queue/scheduler 2>/dev/null || echo '?')"
}

# ------------------------------------------------------------------------------
# Módulos
# ------------------------------------------------------------------------------
apply_vaapi() {
    log_step "VA-API: decodificación H.264/HEVC por hardware"
    if rpm -q mesa-va-drivers-freeworld >/dev/null 2>&1; then
        log_success "mesa-va-drivers-freeworld ya está instalado."
        return 0
    fi
    if ! dnf repolist --enabled 2>/dev/null | grep -q '^rpmfusion-free '; then
        log_error "RPM Fusion Free no está habilitado; no se puede instalar el driver."
        return 1
    fi
    # libva busca primero en /usr/lib64/dri-freeworld, así que convive con el
    # driver de Fedora sin necesidad de 'dnf swap'.
    $SUDO dnf install -y mesa-va-drivers-freeworld
    $SUDO touch "$STATE_DIR/vaapi.installed"
    if vaapi_has_h264; then
        log_success "VA-API ya expone H.264/HEVC en la Vega de Renoir."
    else
        log_warn "Instalado, pero vainfo aún no muestra H.264. Revisa 'vainfo'."
    fi
}

rollback_vaapi() {
    if $SUDO test -e "$STATE_DIR/vaapi.installed"; then
        $SUDO dnf remove -y mesa-va-drivers-freeworld || true
        $SUDO rm -f "$STATE_DIR/vaapi.installed"
        log_info "Eliminado mesa-va-drivers-freeworld."
    fi
}

apply_memory() {
    log_step "Memoria: zram zstd + sysctl para swap comprimida"
    backup_once "$ZRAM_CONF" "zram-generator.conf"

    # RAM/2 (~9,5 GiB aquí) con zstd guarda más que los 8 GiB con lzo-rle por
    # defecto. El swapfile de Btrfs (prioridad -1) queda solo como reserva.
    $SUDO tee "$ZRAM_CONF" >/dev/null <<'EOF'
# Gestionado por linuxtools/fedora-tools/setup_hardware_tuning.sh
[zram0]
zram-size = min(ram / 2, 16384)
compression-algorithm = zstd
swap-priority = 100
EOF

    # Con reapply_sysctl=1 en tuned, estos valores prevalecen sobre los de
    # cualquier perfil (throughput-performance fija swappiness=10).
    $SUDO tee "$SYSCTL_ZRAM" >/dev/null <<'EOF'
# Gestionado por linuxtools/fedora-tools/setup_hardware_tuning.sh
# zram es mucho más rápido que el NVMe: el kernel debe preferirlo a soltar
# caché de páginas. page-cluster 0 evita leer bloques especulativos.
vm.swappiness = 180
vm.page-cluster = 0
vm.watermark_boost_factor = 0
vm.watermark_scale_factor = 125
EOF
    $SUDO sysctl -q -p "$SYSCTL_ZRAM"

    $SUDO systemctl daemon-reload
    local zram_used
    zram_used=$(swapon --show=NAME,USED --bytes --noheadings | awk '$1=="/dev/zram0" {print $2}')
    if [ "${zram_used:-0}" -lt 536870912 ]; then
        $SUDO systemctl restart systemd-zram-setup@zram0.service
        log_success "zram recreado: $(lsblk -dno SIZE /dev/zram0 | tr -d " ") con $(sed 's/.*\[\(.*\)\].*/\1/' /sys/block/zram0/comp_algorithm)."
    else
        log_warn "zram tiene datos en uso; el nuevo tamaño y algoritmo se aplicarán al reiniciar."
    fi
}

rollback_memory() {
    $SUDO rm -f "$SYSCTL_ZRAM"
    if restore_backup "$ZRAM_CONF" "zram-generator.conf"; then
        $SUDO systemctl daemon-reload
        log_info "Restaurada la configuración de zram (efectiva al reiniciar)."
    fi
    $SUDO sysctl -q --system
}

apply_power() {
    log_step "Energía: tuned balanced y nmi_watchdog"
    local current
    current=$(tuned-adm active 2>/dev/null | sed 's/.*: //')
    if ! $SUDO test -e "$STATE_DIR/tuned-profile"; then
        echo "$current" | $SUDO tee "$STATE_DIR/tuned-profile" >/dev/null
    fi

    # throughput-performance es un perfil de servidor: gobernador performance
    # fijo con acpi-cpufreq. balanced deja que tuned-ppd pase a
    # balanced-battery al desenchufar; "Rendimiento" sigue en el menú de KDE.
    if [ "$current" != "balanced" ]; then
        $SUDO tuned-adm profile balanced
    fi

    $SUDO tee "$SYSCTL_LAPTOP" >/dev/null <<'EOF'
# Gestionado por linuxtools/fedora-tools/setup_hardware_tuning.sh
# El watchdog NMI despierta los 6 núcleos periódicamente; en un portátil de
# escritorio no aporta nada y cuesta batería.
kernel.nmi_watchdog = 0
EOF
    $SUDO sysctl -q -p "$SYSCTL_LAPTOP"
    log_success "Perfil: $(tuned-adm active | sed 's/.*: //'), gobernador: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)."
}

rollback_power() {
    $SUDO rm -f "$SYSCTL_LAPTOP"
    if $SUDO test -e "$STATE_DIR/tuned-profile"; then
        local previous
        previous=$($SUDO cat "$STATE_DIR/tuned-profile")
        if [ -n "$previous" ]; then
            $SUDO tuned-adm profile "$previous" || true
        fi
        $SUDO rm -f "$STATE_DIR/tuned-profile"
        log_info "Restaurado el perfil tuned: $previous."
    fi
    $SUDO sysctl -q --system
}

apply_fstab() {
    log_step "Btrfs: noatime"
    backup_once "$FSTAB" "fstab"

    local tmp
    tmp=$(mktemp)
    # Solo líneas btrfs activas cuyas opciones aún no incluyen noatime.
    awk 'BEGIN{OFS=" "}
         /^[[:space:]]*#/ || NF < 4 {print; next}
         $3 == "btrfs" && $4 !~ /(^|,)noatime(,|$)/ {
             gsub(/(^|,)relatime/, "", $4); sub(/^,/, "", $4)
             $4 = $4 ",noatime"
         }
         {print}' "$FSTAB" > "$tmp"

    if cmp -s "$tmp" "$FSTAB"; then
        rm -f "$tmp"
        log_success "fstab ya usa noatime en Btrfs."
        return 0
    fi

    if ! findmnt --verify --tab-file "$tmp" >/dev/null 2>&1; then
        rm -f "$tmp"
        log_error "El fstab generado no supera 'findmnt --verify'; no se modifica."
        return 1
    fi

    $SUDO install -m 0644 "$tmp" "$FSTAB"
    rm -f "$tmp"
    $SUDO systemctl daemon-reload

    local target
    while read -r target; do
        $SUDO mount -o remount,noatime "$target"
    done < <(findmnt -t btrfs -lno TARGET)
    log_success "noatime activo en: $(findmnt -t btrfs -lno TARGET | tr '\n' ' ')"
}

rollback_fstab() {
    if restore_backup "$FSTAB" "fstab"; then
        $SUDO systemctl daemon-reload
        local target
        while read -r target; do
            $SUDO mount -o remount,relatime "$target" || true
        done < <(findmnt -t btrfs -lno TARGET)
        log_info "Restaurado /etc/fstab original."
    fi
}

# Servicios candidatos: "unidad|motivo". El motivo solo se usa en el log; la
# condición para desactivar cada grupo está en service_not_needed().
SERVICES_DISABLED="$STATE_DIR/services.disabled"
SERVICE_CANDIDATES=(
    "livesys.service|resto del USB de instalación"
    "livesys-late.service|resto del USB de instalación"
    "qemu-guest-agent.service|agente para invitados QEMU; esto es hardware real"
    "vboxservice.service|agente para invitados VirtualBox; esto es hardware real"
    "vmtoolsd.service|agente para invitados VMware; esto es hardware real"
    "vgauthd.service|agente para invitados VMware; esto es hardware real"
    "intel_lpmd.service|solo para CPUs Intel"
    "thermald.service|solo para CPUs Intel"
    "mcelog.service|no soporta AMD Zen (falla al arrancar); lo sustituye rasdaemon"
    "lvm2-monitor.service|no hay volúmenes LVM"
    "mdmonitor.service|no hay arrays RAID md"
    "iscsi-onboot.service|no se usa iSCSI"
    "iscsi-starter.service|no se usa iSCSI"
    "iscsid.socket|no se usa iSCSI"
    "iscsiuio.socket|no se usa iSCSI"
    "ModemManager.service|no hay módem WWAN"
    "sssd.service|autenticación local (authselect sin sssd)"
    "rsyslog.service|duplica en disco lo que guarda journald"
    "fstrim.timer|Btrfs ya monta con discard=async"
)

service_not_needed() {
    case "$1" in
        livesys*.service) return 0 ;;
        qemu-guest-agent.service|vboxservice.service|vmtoolsd.service|vgauthd.service)
            [ "$(systemd-detect-virt 2>/dev/null)" = "none" ] ;;
        intel_lpmd.service|thermald.service|mcelog.service)
            grep -q 'AuthenticAMD' /proc/cpuinfo ;;
        lvm2-monitor.service)
            ! lsblk -no TYPE | grep -q '^lvm$' ;;
        mdmonitor.service)
            ! grep -q '^md' /proc/mdstat 2>/dev/null ;;
        iscsi*)
            ! ls /sys/class/iscsi_session/* >/dev/null 2>&1 ;;
        ModemManager.service)
            ! mmcli -L 2>/dev/null | grep -q '/Modem/' ;;
        sssd.service)
            ! grep -qE '^(sssd|winbind)' /etc/authselect/authselect.conf 2>/dev/null ;;
        rsyslog.service)
            # Sin journal persistente, rsyslog sería el único log en disco.
            [ -d /var/log/journal ] ;;
        fstrim.timer)
            ! findmnt -t btrfs -lno OPTIONS | grep -qv 'discard=async' ;;
        *) return 1 ;;
    esac
}

apply_services() {
    log_step "Servicios: desactivar los que no aplican a este hardware"
    $SUDO touch "$SERVICES_DISABLED"

    # rasdaemon primero, para no quedarse sin registro de errores de hardware.
    if grep -q 'AuthenticAMD' /proc/cpuinfo; then
        if ! rpm -q rasdaemon >/dev/null 2>&1; then
            $SUDO dnf install -y rasdaemon
            $SUDO touch "$STATE_DIR/rasdaemon.installed"
        fi
        if ! systemctl is-enabled -q rasdaemon.service 2>/dev/null; then
            $SUDO systemctl enable --now rasdaemon.service
            $SUDO touch "$STATE_DIR/rasdaemon.enabled"
        fi
        log_success "rasdaemon activo (errores MCE/PCIe en 'ras-mc-ctl --summary')."
    fi

    local entry unit reason changed=0
    for entry in "${SERVICE_CANDIDATES[@]}"; do
        unit="${entry%%|*}"
        reason="${entry#*|}"
        systemctl is-enabled -q "$unit" 2>/dev/null || continue
        if ! service_not_needed "$unit"; then
            log_info "Se mantiene $unit: la comprobación indica que sí se usa."
            continue
        fi
        if $SUDO systemctl disable --now "$unit" >/dev/null 2>&1; then
            # Registrar solo una vez para que la reversión no lo repita.
            $SUDO grep -qxF "$unit" "$SERVICES_DISABLED" \
                || echo "$unit" | $SUDO tee -a "$SERVICES_DISABLED" >/dev/null
            log_success "Desactivado $unit ($reason)."
            changed=$((changed + 1))
        else
            log_warn "No se pudo desactivar $unit."
        fi
    done
    # Limpia el estado "failed" que dejó mcelog.
    $SUDO systemctl reset-failed >/dev/null 2>&1 || true

    if [ "$changed" -eq 0 ]; then
        log_success "No quedaban servicios innecesarios activos."
    fi
}

rollback_services() {
    if $SUDO test -s "$SERVICES_DISABLED"; then
        local unit
        while read -r unit; do
            [ -n "$unit" ] || continue
            # Solo se reactiva; arrancar livesys o agentes de VM no tiene sentido.
            $SUDO systemctl enable "$unit" >/dev/null 2>&1 \
                && log_info "Reactivado $unit (arranca en el próximo inicio)." \
                || log_warn "No se pudo reactivar $unit."
        done < <($SUDO cat "$SERVICES_DISABLED")
    fi
    $SUDO rm -f "$SERVICES_DISABLED"

    if $SUDO test -e "$STATE_DIR/rasdaemon.enabled"; then
        $SUDO systemctl disable --now rasdaemon.service >/dev/null 2>&1 || true
        $SUDO rm -f "$STATE_DIR/rasdaemon.enabled"
    fi
    if $SUDO test -e "$STATE_DIR/rasdaemon.installed"; then
        $SUDO dnf remove -y rasdaemon || true
        $SUDO rm -f "$STATE_DIR/rasdaemon.installed"
        log_info "Eliminado rasdaemon."
    fi
}

apply_all() {
    check_fedora
    check_hardware
    prepare_state_dir
    apply_vaapi
    apply_memory
    apply_power
    apply_fstab
    apply_services
    log_success "Ajustes aplicados. Reinicia para confirmar que todo persiste."
}

rollback_all() {
    log_step "Revirtiendo ajustes de hardware"
    rollback_vaapi
    rollback_memory
    rollback_power
    rollback_fstab
    rollback_services
    log_success "Todo restaurado a la configuración previa."
}

show_menu() {
    while true; do
        echo -e "\n${CYAN}==================================================${RESET}"
        echo -e "${BOLD}${GREEN}        AJUSTE DE HARDWARE (HP Pavilion 15-eh0)  ${RESET}"
        echo -e "${CYAN}==================================================${RESET}"
        echo -e "  1) Ver ${BOLD}diagnóstico${RESET} del hardware y ajustes"
        echo -e "  2) Aplicar ${BOLD}todos${RESET} los ajustes"
        echo -e "  3) Solo ${BOLD}VA-API${RESET} (H.264/HEVC por hardware)"
        echo -e "  4) Solo ${BOLD}memoria${RESET} (zram zstd + sysctl)"
        echo -e "  5) Solo ${BOLD}energía${RESET} (tuned balanced, nmi_watchdog)"
        echo -e "  6) Solo ${BOLD}Btrfs noatime${RESET}"
        echo -e "  7) Solo ${BOLD}servicios${RESET} innecesarios"
        echo -e "  8) ${BOLD}Revertir${RESET} todos los ajustes"
        echo -e "  9) Salir"
        echo -e "${CYAN}--------------------------------------------------${RESET}"
        echo -ne "Opción: "
        local choice
        read -r choice
        case "$choice" in
            1) show_status ;;
            2) apply_all || true ;;
            3) check_fedora; check_hardware; prepare_state_dir; apply_vaapi || true ;;
            4) check_fedora; check_hardware; prepare_state_dir; apply_memory || true ;;
            5) check_fedora; check_hardware; prepare_state_dir; apply_power || true ;;
            6) check_fedora; check_hardware; prepare_state_dir; apply_fstab || true ;;
            7) check_fedora; check_hardware; prepare_state_dir; apply_services || true ;;
            8) rollback_all || true ;;
            9) return 0 ;;
            *) log_error "Opción inválida." ;;
        esac
    done
}

show_help() {
    echo "Uso: $0 [opción]"
    echo "Ajusta Fedora al HP Pavilion 15-eh0 (Ryzen 5 4500U / Renoir)."
    echo ""
    echo "  -c, --check, --status  Diagnóstico sin modificar nada"
    echo "  --all                  Aplica todos los módulos"
    echo "  --vaapi                Decodificación H.264/HEVC por hardware"
    echo "  --memory               zram zstd (RAM/2) + sysctl para zram"
    echo "  --power                tuned balanced + nmi_watchdog=0"
    echo "  --fstab                noatime en Btrfs"
    echo "  --services             Desactiva servicios que no aplican (y mcelog -> rasdaemon)"
    echo "  -r, --rollback         Revierte todo lo aplicado por este script"
    echo "  -y, --yes              No pedir confirmación"
    echo "  -h, --help             Muestra esta ayuda"
}

ACTION=""
while [ $# -gt 0 ]; do
    case "$1" in
        -y|--yes) ASSUME_YES=true ;;
        -c|--check|--status) ACTION="status" ;;
        --all) ACTION="all" ;;
        --vaapi) ACTION="vaapi" ;;
        --memory|--zram) ACTION="memory" ;;
        --power) ACTION="power" ;;
        --fstab|--noatime) ACTION="fstab" ;;
        --services) ACTION="services" ;;
        -r|--rollback) ACTION="rollback" ;;
        -h|--help) show_help; exit 0 ;;
        *) log_error "Opción no reconocida: $1"; show_help; exit 1 ;;
    esac
    shift
done

case "$ACTION" in
    status) show_status ;;
    all) apply_all ;;
    vaapi|memory|power|fstab|services)
        check_fedora
        check_hardware
        prepare_state_dir
        "apply_$ACTION"
        ;;
    rollback) rollback_all ;;
    "") show_menu ;;
esac
