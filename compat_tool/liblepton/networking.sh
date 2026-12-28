##!/bin/bash

# setup_container fills these in once for the context being started, see
# cache_podman_ips. Every podman_ip/podman_ipv6 call used to run `podman inspect`
# (12 times during a launch); the value doesn't change while we're starting.
LEPTON_IP_CONTEXT=""
LEPTON_IP=""
LEPTON_IP6=""

function cache_podman_ips()
{
    LEPTON_IP_CONTEXT=""
    LEPTON_IP="$(podman_ip)"
    LEPTON_IP6="$(podman_ipv6)"
    LEPTON_IP_CONTEXT="${LEPTON_CONTEXT}"
}

function podman_ip()
{
    if [[ -n "${LEPTON_IP_CONTEXT}" && "${LEPTON_IP_CONTEXT}" == "${1:-${LEPTON_CONTEXT}}" ]]; then
        print "${LEPTON_IP}"
        return
    fi

    local PODMAN_IP="$(podman inspect -f '{{ index .Config.Labels "IP" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true)"
    if [[ -n "${PODMAN_IP}" ]]; then
        print "${PODMAN_IP}"
        return
    fi

    # Attempt to use the same IP as the default route so that applications that
    # lookup their own IP have a shareable value
    PODMAN_IP="$(ip route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}')"
    if [[ -n "${PODMAN_IP}" ]]; then
        print "${PODMAN_IP}"
        return
    fi

    # Fallback
    local FALLBACK_SUBNET="10.0.4"
    if [[ -z "${PODMAN_IP}" ]]; then
        PODMAN_IP="${FALLBACK_SUBNET}.$(($(lepton_port_offset)*4 % 256))"
        if [[ "${PODMAN_IP}" == "${FALLBACK_SUBNET}.0" ]] || [[ "${PODMAN_IP}" == "${FALLBACK_SUBNET}.255" ]]; then
            PODMAN_IP="${FALLBACK_SUBNET}.2"
        fi
    fi
    print "${PODMAN_IP}"
}

function podman_subnet()
{
    local ip="$(podman_ip)"
    print "${ip%.*}"
}

# The IPv6 address of the container's eth0, chosen like podman_ip: the label of
# a running context, then the host's own address. Prints nothing if the host
# has no IPv6, in which case the container stays IPv4-only.
function podman_ipv6()
{
    if [[ ! -d /proc/sys/net/ipv6 ]]; then
        return 0
    fi

    if [[ -n "${LEPTON_IP_CONTEXT}" && "${LEPTON_IP_CONTEXT}" == "${1:-${LEPTON_CONTEXT}}" ]]; then
        print "${LEPTON_IP6}"
        return 0
    fi

    local PODMAN_IPV6="$(podman inspect -f '{{ index .Config.Labels "IP6" }}' "lepton-${1:-${LEPTON_CONTEXT}}" 2>/dev/null || true)"
    if [[ -n "${PODMAN_IPV6}" ]] && [[ "${PODMAN_IPV6}" != "<no value>" ]]; then
        print "${PODMAN_IPV6}"
        return 0
    fi

    # Attempt to use the same IP as the default route so that applications that
    # lookup their own IP have a shareable value
    PODMAN_IPV6="$(ip -6 route get 2001:4860:4860::8888 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
    if [[ -n "${PODMAN_IPV6}" ]]; then
        print "${PODMAN_IPV6}"
        return 0
    fi

    # Without an IPv6 default route, use the host's first stable global
    # address, e.g. the one on a USB network link to a development machine.
    PODMAN_IPV6="$(ip -6 -o addr show scope global primary -deprecated -tentative 2>/dev/null | awk '{sub(/\/.*/, "", $4); print $4; exit}' || true)"
    if [[ -n "${PODMAN_IPV6}" ]]; then
        print "${PODMAN_IPV6}"
        return 0
    fi

    # Fallback: a unique local address, only reachable from this host
    print "fd4c:6570:746f:6e00::$(printf "%x" "$(($(lepton_port_offset) + 2))")"
}

# Prefix length used for the container's IPv6 address
function podman_ipv6_prefix_length()
{
    print 64
}

function lepton_port_offset()
{
    if [[ "${LEPTON_PORT_OFFSET:-}" == "" ]]; then
        setup_podman_port_forwards
    fi
    print "${LEPTON_PORT_OFFSET}"
}

# Collect all forwarded ADB ports
function live_port_forwarding_offsets()
{
    for CONTEXT in $(list_live_contexts); do
        local OTHER_ADB_PORT="$(adb_port "${CONTEXT}")"
        if [[ -n "${OTHER_ADB_PORT}" ]]; then
            println $((${OTHER_ADB_PORT} - 5555))
        fi
    done | sort -n
}

function setup_podman_port_forwards()
{
    local PORT_FORWARDING_OFFSETS=( $(live_port_forwarding_offsets) )
    if [[ "${#PORT_FORWARDING_OFFSETS[@]}" == 0 ]]; then
        export LEPTON_PORT_OFFSET=0
        return
    fi

    for idx in $(seq 0 "$((${PORT_FORWARDING_OFFSETS[-1]} + 1))"); do
        # Have we found a hole in our port forwarding offsets?
        if [[ " ${PORT_FORWARDING_OFFSETS[@]} " != *" ${idx} "* ]]; then
            export LEPTON_PORT_OFFSET=${idx}
            return
        fi
    done

    die "Unable to auto-forward ports!"
}

function podman_network_options()
{
    local PODMAN_NETWORK_OPTIONS=""

    # Using a network type which works without root (pasta)

    # Most of the following options need to match what we have in
    # generate_ipconfig_txt.

    # This is how the network interface will be named inside the container.
    PODMAN_NETWORK_OPTIONS+="-I eth0"

    # The address of the network interface inside the container
    PODMAN_NETWORK_OPTIONS+=" -a $(podman_ip)"

    local PODMAN_IPV6="$(podman_ipv6)"
    if [[ -n "${PODMAN_IPV6}" ]]; then
        # Android's static ethernet configuration (ipconfig.txt) is IPv4 only,
        # keep_container_ipv6 puts this address on eth0. NDP stays enabled so
        # the container can resolve its neighbours, but without router
        # advertisements, so Android doesn't configure IPv6 on its own.
        PODMAN_NETWORK_OPTIONS+=" -a ${PODMAN_IPV6}"
        PODMAN_NETWORK_OPTIONS+=" --no-ra"
    else
        PODMAN_NETWORK_OPTIONS+=" --ipv4-only"
        PODMAN_NETWORK_OPTIONS+=" --no-ndp"
    fi

    # The gateway that the network inside the container expects
    PODMAN_NETWORK_OPTIONS+=" -g $(podman_subnet).1"

    # MTU
    PODMAN_NETWORK_OPTIONS+=" -m 1500"

    # We use a static ip configuration
    PODMAN_NETWORK_OPTIONS+=" --no-dhcpv6 --no-dhcp"

    # We need to map the gateway otherwise steamclient can't connect.
    PODMAN_NETWORK_OPTIONS+=" --map-gw"

    if [[ "${LEPTON_NO_PORT_FORWARDING:-false}" != "false" ]]; then
        PODMAN_NETWORK_OPTIONS+=" -t $(adb_tls_port) -t $(adb_pairing_port) -t $(lldb_port) -t $(gdb_port)"
    elif command -v pesto >/dev/null; then
        # The ports that are bound in the container except unencrypted adb (-t ~<adb_port>,auto),
        # which is only forwarded from the USB network links. forward_ports adds those forwards
        # through pasta's control socket, as podman splits these options at commas.
        PODMAN_NETWORK_OPTIONS+=" -t none"
        PODMAN_NETWORK_OPTIONS+=" -u auto"
    else
        PODMAN_NETWORK_OPTIONS+=" -t auto"
        PODMAN_NETWORK_OPTIONS+=" -u auto"
    fi
    if command -v pesto >/dev/null; then
        PODMAN_NETWORK_OPTIONS+=" -c $(pasta_socket)"
    fi

    PODMAN_NETWORK_OPTIONS+=" --no-splice"

    PODMAN_NETWORK_OPTIONS+=" --log-file=/dev/null"

    # Since the dns is configured to this address in generate_ipconfig_txt we
    # need to forward requests on it.
    PODMAN_NETWORK_OPTIONS+=" --dns-forward $(podman_subnet).1"

    print "--network=pasta:${PODMAN_NETWORK_OPTIONS// /,}"
}

# The control socket of pasta(1) for the context's container, for pesto(1) (see forward_ports).
# It goes with the prefix.
function pasta_socket()
{
    print "$(prefix "$@")/pasta.sock"
}

# Add the forwards to the context's pasta that its options can't have (see
# podman_network_options): the ports that are bound in the container except unencrypted adb
# (adb_port), and adb_port from the device's address on each USB network link to a development
# machine (adb_usb_interfaces) as it shows up (ip monitor, in devmode). The latter stay when a link
# goes away, and work again when it comes back with the same address. Runs until killed with the
# lepton that started the container (see kill_descendants).
function forward_ports()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    local SOCKET="$(pasta_socket "${CONTEXT}")"
    local PORT="$(adb_port "${CONTEXT}")"
    local PATTERN="$(adb_usb_interfaces)"
    local -A FORWARDED=()
    local LINE INTF ADDRESS

    # podman has started pasta by the time the container runs.
    podman wait --condition=running "lepton-${CONTEXT}" >/dev/null 2>&1 || return 0
    [[ -S "${SOCKET}" ]] || return 0

    if [[ "${LEPTON_NO_PORT_FORWARDING:-false}" == "false" ]]; then
        pesto -A -t "~${PORT},auto" "${SOCKET}" >/dev/null ||
            println "Failed to forward the ports of lepton-${CONTEXT}"
    fi

    steamos_devmode_enabled || return 0

    # The addresses as they are added, and those that are there already (listed after ip monitor
    # has started, so that none get lost in between).
    while read -r LINE; do
        [[ -S "${SOCKET}" ]] || break
        # e.g. "7: usb0    inet 10.86.200.233/29 brd ...", but not "Deleted 7: usb0 ..."
        [[ "${LINE}" =~ ^[0-9]+:\ +([^ ]+)\ +inet\ ([0-9.]+)/ ]] || continue
        INTF="${BASH_REMATCH[1]}"
        ADDRESS="${BASH_REMATCH[2]}"
        # shellcheck disable=SC2053 # PATTERN is a pattern
        if [[ "${INTF}" == ${PATTERN} && -z "${FORWARDED[${ADDRESS}]:-}" ]] &&
            pesto -A -t "${ADDRESS}/${PORT}" "${SOCKET}" >/dev/null 2>&1; then
            FORWARDED[${ADDRESS}]=1
        fi
    done < <(
        ip -4 -o monitor address 2>/dev/null &
        ip -4 -o addr show 2>/dev/null
        wait
    )
}

function setup_podman_network()
{
    if is_sysbake; then
        podman_cmdline "--network=none"
    else
        setup_podman_port_forwards
        export LEPTON_ADB_PORT="${LEPTON_ADB_PORT:-$((5555 + $(lepton_port_offset)))}"
        export LEPTON_ADB_TLS_PORT="${LEPTON_ADB_TLS_PORT:-$((6555 + $(lepton_port_offset)))}"
        export LEPTON_ADB_PAIRING_PORT="${LEPTON_ADB_PAIRING_PORT:-$((7555 + $(lepton_port_offset)))}"
        export LEPTON_GDB_PORT="${LEPTON_GDB_PORT:-$((1337 + $(lepton_port_offset)))}"
        export LEPTON_LLDB_PORT="${LEPTON_LLDB_PORT:-$((2337 + $(lepton_port_offset)))}"
        podman_cmdline "$(podman_network_options)"
        podman_cmdline "--add-host=host.containers.internal:$(podman_subnet).1"
    fi
}

# Android's IpClient turns IPv6 off and on again on eth0 whenever it starts
# provisioning it, which removes every IPv6 address on it, and ipconfig.txt
# can't carry an IPv6 address. Watch eth0's addresses from inside the container
# and put ours back whenever it is missing. Returns when the container stops.
function keep_container_ipv6()
{
    local CONTEXT="${1:-${LEPTON_CONTEXT}}"
    local PODMAN_IPV6="$(podman_ipv6 "${CONTEXT}")"
    if [[ -z "${PODMAN_IPV6}" ]]; then
        return 0
    fi

    podman wait --condition=running "lepton-${CONTEXT}" >/dev/null 2>&1 || return 0

    LEPTON_CONTEXT="${CONTEXT}" podman_attach_no_context_check --no-term sh -c '
        ensure() {
            ip -6 addr show dev eth0 | grep -qF "inet6 $1 " ||
                ip -6 addr add "$1" dev eth0 nodad 2>/dev/null
        }
        ensure "$1"
        ip -6 monitor address | while read -r line; do
            case "$line" in
                *" eth0 "*) ensure "$1" ;;
            esac
        done
    ' sh "${PODMAN_IPV6}/$(podman_ipv6_prefix_length)" </dev/null >/dev/null 2>&1 || true
}

# Note; cannot write strings longer than 255 characters :P
function writeString()
{
    printf "\x00\x$(printf "%x" "${#1}")"
    printf "${1}"
}

function generate_ipconfig_txt()
{
    # File format version 3
    printf "\x00\x00\x00\x03"

    writeString "ipAssignment"
    writeString "STATIC"
    writeString "linkAddress"
    writeString "$(podman_ip)"
    printf "\x00\x00\x00\x$(printf "%x" "24")" # subnet mask /24
    writeString "gateway"
    printf "\x00\x00\x00\x00" # default route
    printf "\x00\x00\x00\x01" # have a gateway
    writeString "$(podman_subnet).1"
    writeString "dns"
    writeString "$(podman_subnet).1"
    writeString "proxySettings"
    writeString "NONE"
    writeString "id"
    writeString "eth0"
    writeString "eos"
}
