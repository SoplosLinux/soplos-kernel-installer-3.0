#!/bin/bash
# soplos-eac: prepares a boot for Easy Anti-Cheat Linux v2 on Soplos Linux with
# the Debian kernel (signed by Debian), for GRUB, systemd-boot and Limine.
#
#   sudo bash soplos-eac.sh            interactive setup (detects the boot loader)
#   sudo soplos-eac boot               restart once into the Easy Anti-Cheat boot
#   sudo soplos-eac status             check the requirements in the running boot
#   sudo soplos-eac remove             undo everything
#   sudo soplos-eac refresh            update after a kernel change (run by a hook)
#
# GRUB: an extra GRUB entry; the chain is shim (Microsoft) -> GRUB (Debian) -> kernel (Debian).
# systemd-boot: SLI installs the systemd-boot of Debian (signed by Debian) and takes shim
# out, so with Secure Boot on the firmware refuses it: the firmware only trusts
# Microsoft, and Debian's signature is only trusted by shim. Installing shim-signed puts
# shim back in front of it: the systemd-boot package of Debian does that by itself (its
# trigger on /usr/lib/shim) with a firmware entry, first in the boot order, that starts
# shim -> \EFI\systemd\systemd-bootx64.efi. shim-signed asks for "grub-efi-amd64-bin |
# systemd-boot", so GRUB does not come in. The EAC entry is one more entry of the same
# menu: it can be picked there or set as the default one in the systemd-boot editor.
# Limine: the normal boot loader stays as it is. A separate firmware entry "Soplos EAC"
# (shim -> systemd-boot signed by Debian -> Debian kernel) is used for one boot only
# (BootNext), as CachyOS does with its own key.
#
# Requirements: https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2
set -Eeuo pipefail
# An unexpected failure stops the script: it always says where, so the window can show it.
trap 'echo "ERROR: fallo inesperado en la línea $LINENO: $BASH_COMMAND" >&2' ERR
export PATH="/usr/local/sbin:/usr/sbin:/sbin:$PATH"

CONF=/etc/soplos-eac.conf
SELF=/usr/local/sbin/soplos-eac
HOOKS="/etc/kernel/postinst.d/zz-soplos-eac /etc/kernel/postrm.d/zz-soplos-eac"
GRUB_ENTRY=/etc/grub.d/42_soplos_eac
BIN_DIR=/usr/lib/soplos-eac
LABEL="Soplos EAC"
SD_ENTRY=soplos-eac.conf
# intel_iommu=on goes on every processor: on a full AMD computer the IOMMU check only
# passed with it (seen on bare metal by the community).
EAC_OPTS="lockdown=integrity module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1 iommu.passthrough=0 intel_iommu=on"

say()  { echo "==> $*"; }
warn() { echo "AVISO: $*" >&2; }
die()  { echo "ERROR: $*" >&2; exit 1; }
ask()  { if [ "${SOPLOS_EAC_YES:-0}" = 1 ]; then return 0; fi; local a; read -r -p "$1 [s/N] " a; [[ "$a" =~ ^[sSyY] ]]; }
need_root() { [ "$(id -u)" = 0 ] || die "ejecútalo con sudo"; }

# Number of the firmware entry of the launcher, empty if there is none.
fw_num() { efibootmgr | sed -n "s/^Boot\([0-9A-Fa-f]\{4\}\)\*\? $LABEL\(\t.*\)\?$/\1/p" | head -n 1; }

esp_path() {
    local p
    for p in /boot/efi /efi /boot; do
        if mountpoint -q "$p" && [ "$(findmnt -no FSTYPE "$p")" = vfat ] && [ -d "$p/EFI" ]; then
            echo "$p"; return
        fi
    done
    die "no se encuentra la partición EFI montada"
}

# Newest Debian kernel; rt and cloud kernels are left out.
find_kernel() {
    KIMG=$(ls -1 /boot/vmlinuz-*-amd64 2>/dev/null | grep -vE -- '-(rt|cloud)-amd64$' | sort -V | tail -n 1 || true)
    [ -n "$KIMG" ] || return 1
    KVER=${KIMG#/boot/vmlinuz-}
    KINITRD=/boot/initrd.img-$KVER
    [ -f "$KINITRD" ] || die "falta $KINITRD"
    sbverify --list "$KIMG" 2>/dev/null | grep -q "Debian Secure Boot" || die "$KIMG no está firmado por Debian"
}

# Command line of the system, without the boot image, the initrd and the options set here.
base_cmdline() {
    local src=/proc/cmdline
    [ "$LOADER" != grub ] && [ -s /etc/kernel/cmdline ] && src=/etc/kernel/cmdline
    local c
    c=$(tr ' ' '\n' < "$src" \
        | grep -vE '^(BOOT_IMAGE=|initrd=|lockdown=|module\.sig_enforce=|sysctl\.kernel\.kexec_load_disabled=|iommu\.passthrough=|intel_iommu=|lsm=)' \
        | grep -v '^$' | tr '\n' ' ')
    echo "$c" | grep -q 'root=' || die "no hay root= en $src"
    echo "$c$EAC_OPTS"
}

# The boot loader the firmware started (shim starts whatever is named grubx64.efi).
detect_loader() {
    local cur path dir f
    cur=$(efibootmgr 2>/dev/null | sed -n 's/^BootCurrent: //p')
    path=$(efibootmgr -v 2>/dev/null | grep -i "^Boot$cur" | grep -oiE '\\EFI\\[^)]*\.efi' | head -n 1 | tr '\\' '/' || true)
    if [ -n "$path" ]; then
        dir="$ESP$(dirname "$path")"
        f="$ESP$path"
        case "$(basename "$path" | tr A-Z a-z)" in shim*|bootx64.efi) [ -f "$dir/grubx64.efi" ] && f="$dir/grubx64.efi";; esac
        if [ -f "$f" ]; then
            if grep -aq "GNU GRUB" "$f"; then echo grub; return; fi
            if grep -aq "systemd-boot" "$f"; then echo systemd-boot; return; fi
            if grep -aqi "limine" "$f"; then echo limine; return; fi
        fi
    fi
    if [ -f /etc/limine-soplos/install.conf ]; then echo limine
    elif [ -f "$ESP/loader/loader.conf" ]; then echo systemd-boot
    elif [ -f /boot/grub/grub.cfg ]; then echo grub
    else echo unknown; fi
}

choose_loader() {
    case "${SOPLOS_EAC_LOADER:-}" in
        grub|systemd-boot|limine) LOADER="$SOPLOS_EAC_LOADER"; return 0;;
    esac
    local found n
    found=$(detect_loader)
    echo
    echo "Gestor de arranque detectado: $found"
    echo "  1) GRUB"
    echo "  2) systemd-boot"
    echo "  3) Limine"
    echo "  4) Salir"
    case "$found" in grub) n=1;; systemd-boot) n=2;; limine) n=3;; *) n="";; esac
    read -r -p "Elige el gestor que usas [${n:-1-4}]: " a
    a=${a:-$n}
    case "$a" in
        1) LOADER=grub;; 2) LOADER=systemd-boot;; 3) LOADER=limine;; *) exit 0;;
    esac
}

# --- GRUB ----------------------------------------------------------------------

grub_apply() {
    local prefix uuid cmd
    command -v update-grub >/dev/null || die "GRUB no está instalado"
    if mountpoint -q /boot; then prefix=""; else prefix="/boot"; fi
    uuid=$(findmnt -no UUID -T /boot)
    cmd=$(base_cmdline)
    cat > "$GRUB_ENTRY" <<EOF
#!/bin/sh
exec tail -n +3 \$0
menuentry 'Soplos Linux - Easy Anti-Cheat (Debian $KVER)' --class soplos --class gnu-linux {
	insmod part_gpt
	insmod ext2
	search --no-floppy --fs-uuid --set=root $uuid
	linux $prefix/vmlinuz-$KVER $cmd
	initrd $prefix/initrd.img-$KVER
}
EOF
    chmod 755 "$GRUB_ENTRY"
    update-grub
}

# --- systemd-boot and Limine: the EAC entry of the systemd-boot menu ----------------

# Kernel and initrd on the EFI partition, where systemd-boot can read them, and
# the EAC entry that starts them.
esp_entry_apply() {
    local need free cmd
    need=$(du -kc "$KIMG" "$KINITRD" | tail -n 1 | cut -f1)
    free=$(df -k --output=avail "$ESP" | tail -n 1)
    [ -f "$ESP/soplos-eac/vmlinuz" ] && free=$((free + $(du -kc "$ESP/soplos-eac/vmlinuz" "$ESP/soplos-eac/initrd.img" 2>/dev/null | tail -n 1 | cut -f1)))
    [ "$free" -gt "$need" ] || die "la partición EFI tiene $((free/1024)) MiB libres y hacen falta $((need/1024)) MiB"
    install -d "$ESP/soplos-eac" "$ESP/loader/entries"
    install -m 644 "$KIMG" "$ESP/soplos-eac/vmlinuz"
    install -m 644 "$KINITRD" "$ESP/soplos-eac/initrd.img"
    cmd=$(base_cmdline)
    cat > "$ESP/loader/entries/$SD_ENTRY" <<EOF
title   Soplos Linux - Easy Anti-Cheat (Debian $KVER)
linux   /soplos-eac/vmlinuz
initrd  /soplos-eac/initrd.img
options $cmd
EOF
}

# --- systemd-boot: shim in front of the systemd-boot of Debian ----------------------

# The folder of shim on the EFI partition: the systemd-boot package names it
# after the ID of os-release.
shim_vendor() {
    local ID=""
    . /etc/os-release 2>/dev/null || . /usr/lib/os-release
    echo "${ID:-debian}"
}

# Number of the firmware entry that starts that shim, empty if there is none.
# The systemd-boot package creates it with --loader "EFI/<vendor>/shimx64.efi", so
# efibootmgr shows the path without the first backslash (EFI\soplos\shimx64.efi) and
# the second stage after it in UTF-16 hex: only the path is looked for.
sd_shim_num() {
    local vendor
    vendor=$(shim_vendor)
    efibootmgr | grep -i "EFI\\\\$vendor\\\\shimx64\\.efi" | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\).*/\1/p' | head -n 1 || true
}

# The separate firmware entry and loader of the earlier versions, not needed with
# shim in front of systemd-boot.
sd_legacy_remove() {
    local num
    while num=$(fw_num) && [ -n "$num" ]; do efibootmgr -b "$num" -B >/dev/null || break; done
    rm -rf "$ESP/EFI/soplos-eac" "$BIN_DIR"
}

sd_apply() {
    local num first
    # From the kernel hook dpkg is running: no apt there, only the kernel copy.
    if [ "${REFRESH:-0}" != 1 ]; then
        sbverify --list /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed 2>/dev/null | grep -q "Debian Secure Boot" \
            || die "no está instalado el systemd-boot firmado por Debian (systemd-boot-efi-amd64-signed)"
        # With signed GRUB installed, the systemd-boot package leaves the EFI partition to GRUB.
        [ -f /usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed ] \
            && die "está instalado el GRUB firmado (grub-efi-amd64-signed): con él, systemd-boot no pone shim delante"
        sd_legacy_remove
        if dpkg-query -W -f='${Status}' shim-signed 2>/dev/null | grep -q 'install ok installed'; then
            # Already installed but without its entry: unpacking it again fires the trigger of
            # systemd-boot on /usr/lib/shim, which only puts shim back (dpkg-reconfigure would
            # also run bootctl update, which adds firmware entries of its own).
            [ -n "$(sd_shim_num)" ] || apt-get install -y --reinstall shim-signed || die "no se pudo reinstalar shim-signed"
        else
            apt-get install -y shim-signed || die "no se pudo instalar shim-signed"
        fi
        num=$(sd_shim_num)
        [ -n "$num" ] || die "no se ha creado la entrada de la BIOS con shim delante de systemd-boot"
        first=$(efibootmgr | sed -n 's/^BootOrder: //p' | cut -d, -f1)
        if [ "${first^^}" = "${num^^}" ]; then
            say "Entrada de la BIOS: Boot$num, shim -> systemd-boot de Debian (la primera del orden de arranque)"
        else
            warn "la entrada Boot$num (shim -> systemd-boot) no es la primera del orden de arranque: ponla la primera en la BIOS"
        fi
    fi
    esp_entry_apply
}

sd_remove() {
    local conf="$ESP/loader/loader.conf"
    rm -rf "$ESP/soplos-eac" "$ESP/loader/entries/$SD_ENTRY"
    # The editor may have made it the default entry: that line goes with it.
    if [ -f "$conf" ]; then sed -i "/^default[[:space:]]\+$SD_ENTRY[[:space:]]*$/d" "$conf"; fi
    sd_legacy_remove
}

# --- Limine: separate launcher -------------------------------------------------------

# Signed binaries of Debian, taken out of their packages without running their
# scripts: on a Limine system shim-signed would pull grub-efi-amd64-bin in.
fetch_binaries() {
    local tmp p
    tmp=$(mktemp -d)
    ( cd "$tmp" && apt-get download shim-signed shim-helpers-amd64-signed systemd-boot-efi-amd64-signed >/dev/null ) \
        || { rm -rf "$tmp"; [ -f "$BIN_DIR/shimx64.efi" ] && { warn "no se pudieron descargar los binarios, se usan los anteriores"; return 0; }; die "no se pudieron descargar shim y systemd-boot de Debian"; }
    for p in "$tmp"/*.deb; do dpkg-deb -x "$p" "$tmp/x"; done
    install -d "$BIN_DIR"
    install -m 644 "$tmp/x/usr/lib/shim/shimx64.efi.signed" "$BIN_DIR/shimx64.efi"
    install -m 644 "$tmp/x/usr/lib/shim/mmx64.efi.signed" "$BIN_DIR/mmx64.efi"
    install -m 644 "$tmp/x/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed" "$BIN_DIR/systemd-bootx64.efi"
    rm -rf "$tmp"
    sbverify --list "$BIN_DIR/shimx64.efi" | grep -q "Microsoft" || die "shim no está firmado por Microsoft"
    sbverify --list "$BIN_DIR/systemd-bootx64.efi" | grep -q "Debian Secure Boot" || die "systemd-boot no está firmado por Debian"
}

launcher_apply() {
    local dev disk part num
    fetch_binaries
    esp_entry_apply
    # shim starts grubx64.efi from its own folder: there goes the systemd-boot of Debian.
    install -d "$ESP/EFI/soplos-eac"
    install -m 644 "$BIN_DIR/shimx64.efi" "$ESP/EFI/soplos-eac/shimx64.efi"
    install -m 644 "$BIN_DIR/mmx64.efi" "$ESP/EFI/soplos-eac/mmx64.efi"
    install -m 644 "$BIN_DIR/systemd-bootx64.efi" "$ESP/EFI/soplos-eac/grubx64.efi"
    # With Limine nothing else reads loader.conf: make the EAC entry start at once.
    if [ ! -f "$ESP/loader/loader.conf" ]; then
        printf 'default %s\ntimeout 0\n' "$SD_ENTRY" > "$ESP/loader/loader.conf"
    fi
    # Firmware entry, kept out of the boot order.
    if [ -z "$(fw_num)" ]; then
        dev=$(findmnt -no SOURCE "$ESP")
        disk=/dev/$(lsblk -no PKNAME "$dev" | head -n 1)
        part=$(cat "/sys/class/block/$(basename "$dev")/partition")
        efibootmgr --create-only --disk "$disk" --part "$part" --label "$LABEL" --loader '\EFI\soplos-eac\shimx64.efi' >/dev/null
    fi
    num=$(fw_num)
    [ -n "$num" ] || die "no se pudo crear la entrada \"$LABEL\" del firmware"
    say "Entrada del firmware: Boot$num $LABEL (fuera del orden de arranque)"
}

launcher_remove() {
    local esp num
    esp=$(esp_path 2>/dev/null) || return 0
    while num=$(fw_num) && [ -n "$num" ]; do efibootmgr -b "$num" -B >/dev/null || break; done
    rm -rf "$esp/EFI/soplos-eac" "$esp/soplos-eac" "$esp/loader/entries/$SD_ENTRY" "$BIN_DIR"
    if [ -f "$esp/loader/loader.conf" ] && grep -q "^default $SD_ENTRY" "$esp/loader/loader.conf"; then rm -f "$esp/loader/loader.conf"; fi
}

# --- commands ---------------------------------------------------------------------

apply() {
    find_kernel || die "no hay ningún kernel de Debian instalado"
    case "$LOADER" in
        grub) grub_apply;;
        systemd-boot) sd_apply;;
        limine) launcher_apply;;
        *) die "gestor desconocido: $LOADER";;
    esac
}

install_self() {
    [ "$(readlink -f "$0")" = "$SELF" ] || install -m 755 "$0" "$SELF"
    echo "LOADER=$LOADER" > "$CONF"
    for h in $HOOKS; do
        mkdir -p "$(dirname "$h")"
        printf '#!/bin/sh\n%s refresh >/dev/null 2>&1 || true\n' "$SELF" > "$h"
        chmod 755 "$h"
    done
}

cmd_setup() {
    need_root
    [ -d /sys/firmware/efi ] || die "este equipo no ha arrancado en modo UEFI"
    ESP=$(esp_path)
    echo "Soplos EAC: arranque para Easy Anti-Cheat con el kernel de Debian."
    echo "Válido para gráficas AMD e Intel. El driver propietario de NVIDIA no sirve."
    choose_loader
    if ! find_kernel; then
        ask "No hay kernel de Debian. ¿Instalar linux-image-amd64?" || exit 0
        apt-get install -y linux-image-amd64 || die "no se pudo instalar el kernel de Debian"
        find_kernel || die "no se encuentra el kernel de Debian tras instalarlo"
    fi
    command -v sbverify >/dev/null && command -v efibootmgr >/dev/null && command -v mokutil >/dev/null \
        || apt-get install -y sbsigntool efibootmgr mokutil
    echo
    echo "Kernel de Debian: $KVER"
    echo "Gestor: $LOADER"
    if [ "$LOADER" = systemd-boot ]; then
        echo "Se instalará shim (shim-signed) delante de tu systemd-boot de Debian, para que arranque"
        echo "con Secure Boot activo, y se añadirá la entrada de Easy Anti-Cheat a su menú."
    elif [ "$LOADER" = limine ]; then
        echo "Se añadirá una entrada aparte en la BIOS (\"$LABEL\") que solo se usa al jugar."
        echo "Tu gestor actual sigue siendo el de siempre."
    fi
    if mokutil --list-enrolled 2>/dev/null | grep "Subject:" | grep -qv "Debian"; then
        warn "hay claves MOK personales enroladas. Epic las rechaza: bórralas con 'sudo mokutil --reset' (lee la guía)."
    fi
    ask "¿Continuar?" || exit 0
    apply
    install_self
    echo
    say "Hecho."
    echo "Activa Secure Boot en la BIOS si aún no lo está."
    if [ "$LOADER" = grub ]; then
        echo "Para jugar, elige en GRUB 'Soplos Linux - Easy Anti-Cheat', o ejecuta: sudo soplos-eac boot"
    elif [ "$LOADER" = systemd-boot ]; then
        echo "Para jugar, elige 'Soplos Linux - Easy Anti-Cheat' en el menú de systemd-boot o márcala como"
        echo "predeterminada en el editor de systemd-boot."
        echo "Con Secure Boot activo, desde el menú solo arranca el kernel de Debian: los kernels Soplos"
        echo "no llevan firma y necesitan Secure Boot desactivado."
    else
        echo "Para jugar, ejecuta: sudo soplos-eac boot"
        echo "No arranques el kernel de Debian desde el menú de $LOADER: ese arranque no pasa las comprobaciones de EAC."
    fi
    echo "Dentro del arranque EAC, compruébalo con: sudo soplos-eac status"
}

cmd_refresh() {
    need_root
    [ -f "$CONF" ] || exit 0
    . "$CONF"
    ESP=$(esp_path)
    if ! find_kernel; then
        case "$LOADER" in
            grub) rm -f "$GRUB_ENTRY"; update-grub;;
            systemd-boot) sd_remove;;
            *) launcher_remove;;
        esac
        exit 0
    fi
    REFRESH=1
    apply
}

cmd_boot() {
    need_root
    [ -f "$CONF" ] || die "primero ejecuta la configuración: sudo bash soplos-eac.sh"
    . "$CONF"
    if [ "$LOADER" = grub ]; then
        grep -q '^GRUB_DEFAULT=saved' /etc/default/grub 2>/dev/null \
            || die "con GRUB elige 'Soplos Linux - Easy Anti-Cheat' en el menú al arrancar"
        grub-reboot "$(sed -n "s/^menuentry '\([^']*\)'.*/\1/p" "$GRUB_ENTRY")"
    elif [ "$LOADER" = systemd-boot ]; then
        # The EAC entry is in the menu of the systemd-boot of the system: chosen for one boot.
        bootctl set-oneshot "$SD_ENTRY"
    else
        local num
        num=$(fw_num)
        [ -n "$num" ] || die "no existe la entrada \"$LABEL\" del firmware"
        efibootmgr --bootnext "$num" >/dev/null
    fi
    say "Reiniciando en modo Easy Anti-Cheat..."
    systemctl reboot
}

cmd_status() {
    local fails=0
    ok()  { echo "[ OK ] $1"; }
    bad() { echo "[FALLO] $1"; fails=$((fails+1)); }
    mokutil --sb-state 2>/dev/null | grep -q "SecureBoot enabled" && ok "Secure Boot activado" || bad "Secure Boot no está activado"
    [ "$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null)" = 2 ] && ok "TPM 2.0" || bad "no hay TPM 2.0"
    grep -q '\[integrity\]' /sys/kernel/security/lockdown 2>/dev/null && ok "Lockdown en modo integrity" || bad "lockdown no está en modo integrity"
    grep -q 'bpf' /sys/kernel/security/lsm 2>/dev/null && ok "BPF LSM activo" || bad "BPF LSM no está activo"
    [ "$(cat /sys/module/module/parameters/sig_enforce 2>/dev/null)" = Y ] && ok "Firma de módulos obligatoria" || bad "la firma de módulos no es obligatoria"
    [ "$(cat /proc/sys/kernel/kexec_load_disabled 2>/dev/null)" = 1 ] && ok "kexec desactivado" || bad "kexec no está desactivado"
    [ -r /sys/kernel/btf/vmlinux ] && ok "BTF disponible" || bad "no hay BTF"
    if ls /sys/kernel/iommu_groups/*/type >/dev/null 2>&1; then
        if cat /sys/kernel/iommu_groups/*/type | grep -qv -e '^DMA$' -e '^DMA-FQ$'; then bad "hay grupos IOMMU en modo identity (passthrough)"; else ok "IOMMU activo"; fi
    else bad "IOMMU no está activo (actívalo en la BIOS)"; fi
    if mokutil --list-enrolled 2>/dev/null | grep "Subject:" | grep -qv "Debian"; then bad "hay claves MOK personales enroladas"; else ok "Sin claves MOK personales"; fi
    case "$(uname -r)" in *-amd64) ok "Kernel de Debian: $(uname -r)";; *) bad "el kernel en uso no es el de Debian: $(uname -r)";; esac
    echo
    if [ "$fails" = 0 ]; then echo "Todo correcto. Pasar estas comprobaciones no garantiza que el juego lo acepte: eso lo decide Easy Anti-Cheat."
    else echo "$fails comprobaciones fallidas."; fi
}

cmd_remove() {
    need_root
    [ -f "$CONF" ] && . "$CONF" || LOADER=""
    rm -f "$GRUB_ENTRY"
    command -v update-grub >/dev/null && update-grub || true
    if [ "$LOADER" = systemd-boot ] && ESP=$(esp_path 2>/dev/null); then
        sd_remove
    else
        launcher_remove 2>/dev/null || true
    fi
    rm -f $HOOKS "$CONF" "$SELF"
    say "Soplos EAC eliminado. El kernel de Debian sigue instalado: quítalo con apt si no lo quieres."
    # Without shim the systemd-boot of Debian does not start with Secure Boot on.
    [ "$LOADER" = systemd-boot ] && echo "shim se queda instalado: sin él, systemd-boot no arranca con Secure Boot activo."
    true
}

LOADER=""
case "${1:-setup}" in
    setup) cmd_setup;;
    boot) cmd_boot;;
    status) cmd_status;;
    refresh) cmd_refresh;;
    remove) cmd_remove;;
    *) echo "Uso: soplos-eac [setup|boot|status|refresh|remove]"; exit 1;;
esac
