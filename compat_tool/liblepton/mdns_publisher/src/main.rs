use clap::{value_parser, Arg, ArgAction, Command};
use mdns_sd::{DaemonEvent, IfKind, ServiceDaemon, ServiceInfo};
use signal_hook::{consts::{SIGINT, SIGTERM, SIGUSR1}, iterator::Signals};
use std::collections::HashMap;
use std::net::IpAddr;
use std::process::ExitCode;
use std::time::{Duration, Instant};

/// How often the services are announced again. mdns-sd only announces when a service is registered
/// or an interface or address appears. adb 37 doesn't query on interfaces that appeared after it
/// started (e.g. the USB network), so there it relies on announcements to keep the records, which
/// expire after 120s.
const REANNOUNCE_INTERVAL: Duration = Duration::from_secs(60);

/// The IPv4 addresses of each interface that is up and has a link (except loopback), by name.
fn interfaces() -> HashMap<String, Vec<IpAddr>> {
    let mut interfaces: HashMap<String, Vec<IpAddr>> = HashMap::new();
    for intf in if_addrs::get_if_addrs().unwrap_or_default() {
        if !intf.is_loopback() && intf.is_oper_up() && intf.ip().is_ipv4() {
            interfaces.entry(intf.name.clone()).or_default().push(intf.ip());
        }
    }
    interfaces.values_mut().for_each(|addresses| addresses.sort());
    interfaces
}

/// The name systemd-resolved publishes for this host on mDNS (without ".local"), or else the first
/// label of the hostname. It can differ from the hostname after resolved renamed itself because of
/// a conflict on the network.
fn host_name() -> Option<String> {
    let resolved = || {
        let connection = zbus::blocking::Connection::system().ok()?;
        let proxy = zbus::blocking::Proxy::new(
            &connection,
            "org.freedesktop.resolve1",
            "/org/freedesktop/resolve1",
            "org.freedesktop.resolve1.Manager",
        )
        .ok()?;
        proxy.get_property::<String>("LLMNRHostname").ok()
    };
    let hostname = || {
        let hostname = std::fs::read_to_string("/proc/sys/kernel/hostname").ok()?;
        let label = hostname.trim().split('.').next()?.to_string();
        (!label.is_empty()).then_some(label)
    };
    resolved().or_else(hostname)
}

/// Whether `name` matches `pattern`, in which '*' stands for any characters (e.g. "usb*").
fn name_matches(pattern: &str, name: &str) -> bool {
    match pattern.split_once('*') {
        None => pattern == name,
        Some((head, tail)) => {
            let Some(rest) = name.strip_prefix(head) else { return false };
            (0..=rest.len()).any(|i| rest.is_char_boundary(i) && name_matches(tail, &rest[i..]))
        }
    }
}

/// Truncates `s` to the 63 bytes a DNS label can have at most.
fn label(mut s: String) -> String {
    while s.len() > 63 {
        s.pop();
    }
    s
}

fn main() -> ExitCode {
    let matches = Command::new("lepton-mdns-publish")
        .version("1.0")
        .about(
            "Publishes a DNS-SD/mDNS service on every network interface until SIGINT/SIGTERM. \
             SIGUSR1 withdraws the service and announces it again a second later, so clients see \
             it appear again. The service instance is <host>-<name> on the host \
             Android-<host>-<name>.local, and each interface announces its own addresses. <host> \
             is the name systemd-resolved uses for this host on mDNS, so it never takes over the \
             host's own name. With --interface, only on the matching interfaces, whenever they exist.",
        )
        .arg(
            Arg::new("no-host-prefix")
                .long("no-host-prefix")
                .help("Name the instance <name>, without the host's name in front")
                .action(ArgAction::SetTrue),
        )
        .arg(
            Arg::new("interface")
                .long("interface")
                .value_name("PATTERN")
                .help("Publish only on network interfaces matching this name, in which '*' matches any characters (e.g. 'usb*'); may be given multiple times")
                .action(ArgAction::Append),
        )
        .arg(
            Arg::new("name")
                .help("The DNS-SD service instance name after the host's name, e.g. 'lepton-foo'")
                .required(true),
        )
        .arg(
            Arg::new("type")
                .help("The DNS-SD service type, e.g. '_adb._tcp'")
                .required(true),
        )
        .arg(
            Arg::new("port")
                .help("The TCP/UDP port the service is reachable on")
                .value_parser(value_parser!(u16))
                .required(true),
        )
        .arg(
            Arg::new("txt")
                .help("A 'key=value' TXT record to attach to the service; may be given multiple times")
                .action(ArgAction::Append),
        )
        .get_matches();

    let name = matches.get_one::<String>("name").unwrap();
    let no_host_prefix = matches.get_flag("no-host-prefix");
    let only_interfaces: Vec<String> =
        matches.get_many::<String>("interface").unwrap_or_default().cloned().collect();
    let service_type = format!("{}.local.", matches.get_one::<String>("type").unwrap());
    let port = *matches.get_one::<u16>("port").unwrap();
    let txt_record: HashMap<String, String> = match matches
        .get_many::<String>("txt")
        .unwrap_or_default()
        .map(|kv| kv.split_once('=').map(|(k, v)| (k.to_string(), v.to_string())).ok_or(kv))
        .collect()
    {
        Ok(txt_record) => txt_record,
        Err(kv) => {
            eprintln!("TXT record '{kv}' is not in 'key=value' form");
            return ExitCode::FAILURE;
        }
    };

    let mut signals = match Signals::new([SIGINT, SIGTERM, SIGUSR1]) {
        Ok(signals) => signals,
        Err(e) => {
            eprintln!("Failed to register signal handlers: {e}");
            return ExitCode::FAILURE;
        }
    };
    // The instance names start with this (e.g. "<host>-" or nothing).
    let prefix = if no_host_prefix {
        String::new()
    } else {
        let Some(host) = host_name() else {
            eprintln!("Failed to get the host's name");
            return ExitCode::FAILURE;
        };
        format!("{host}-")
    };
    let daemon = match ServiceDaemon::new() {
        Ok(daemon) => daemon,
        Err(e) => {
            eprintln!("Failed to start the mDNS responder: {e}");
            return ExitCode::FAILURE;
        }
    };
    // Only answer and announce on the matching interfaces: on none to begin with, and on each one
    // from when it shows up (below). mdns-sd keeps them selected when they go and come back.
    let selected = |intf: &str| only_interfaces.is_empty() || only_interfaces.iter().any(|p| name_matches(p, intf));
    let mut enabled: Vec<String> = Vec::new();
    if !only_interfaces.is_empty() {
        if let Err(e) = daemon.disable_interface(IfKind::All) {
            eprintln!("Failed to select the interfaces {only_interfaces:?}: {e}");
            return ExitCode::FAILURE;
        }
    }
    // mdns-sd picks up new interfaces a few seconds after they appear, but then only announces
    // services that follow the interfaces' addresses themselves, so announce ours then.
    let events = daemon.monitor().ok();
    // Services to register again after saying goodbye for them, and when.
    let mut pending: Vec<(Instant, ServiceInfo)> = Vec::new();

    // One service with the addresses of all interfaces, under the key "" (none without any
    // address). mdns-sd announces only an interface's own addresses on it, so clients see the
    // address on their network. A client on several of this host's networks gets all of them, and
    // adb then connects to one of them at random and never moves a connection to another address.
    let mut services: HashMap<String, (Vec<IpAddr>, ServiceInfo)> = HashMap::new();
    let mut announced = Instant::now();
    loop {
        // SIGUSR1: announce the services again (see below). Anything else: stop.
        let mut reannounce = false;
        let mut stop = false;
        for signal in signals.pending() {
            match signal {
                SIGUSR1 => reannounce = true,
                _ => stop = true,
            }
        }
        if stop {
            break;
        }

        // Withdraw the service when the addresses changed, and publish it again with the new
        // ones.
        let interfaces: HashMap<String, Vec<IpAddr>> =
            interfaces().into_iter().filter(|(intf, _)| selected(intf)).collect();
        if !only_interfaces.is_empty() {
            for intf in interfaces.keys() {
                if !enabled.contains(intf) {
                    match daemon.enable_interface(IfKind::Name(intf.clone())) {
                        Ok(()) => enabled.push(intf.clone()),
                        Err(e) => eprintln!("Failed to select the interface {intf}: {e}"),
                    }
                }
            }
        }
        let mut addresses: Vec<IpAddr> = interfaces.into_values().flatten().collect();
        addresses.sort();
        let mut current: HashMap<String, Vec<IpAddr>> = HashMap::new();
        if !addresses.is_empty() {
            current.insert(String::new(), addresses);
        }
        services.retain(|intf, (addresses, info)| {
            let unchanged = current.get(intf) == Some(addresses);
            if !unchanged {
                let _ = daemon.unregister(info.get_fullname());
            }
            unchanged
        });
        for (intf, addresses) in current {
            if services.contains_key(&intf) {
                continue;
            }
            let instance = label(format!("{prefix}{name}"));
            let host_name = format!("{}.local.", label(format!("Android-{instance}")));
            match ServiceInfo::new(
                &service_type,
                &instance,
                &host_name,
                &addresses[..],
                port,
                txt_record.clone(),
            ) {
                Ok(info) => {
                    if let Err(e) = daemon.register(info.clone()) {
                        eprintln!("Failed to publish '{instance}': {e}");
                    }
                    services.insert(intf, (addresses, info));
                }
                Err(e) => eprintln!("Invalid service '{instance}': {e}"),
            }
        }

        // When mdns-sd picks up an interface, clients on its network may still have the service
        // from before the interface went away (e.g. after reconnecting to Wi-Fi within 2 minutes).
        // adb then sees no change, so it doesn't connect to the device again. So first say goodbye
        // for the service there, and announce it a second later, so adb sees it disappear and
        // appear again. (Both at once would only refresh the records in adb.)
        for event in events.iter().flat_map(|events| events.try_iter()) {
            if let DaemonEvent::IpAdd(ip) = event {
                for (addresses, info) in services.values() {
                    if addresses.contains(&ip) && daemon.unregister(info.get_fullname()).is_ok() {
                        pending.push((Instant::now() + Duration::from_secs(1), info.clone()));
                    }
                }
            }
        }
        // The same on SIGUSR1 for all services, e.g. after a host paired with adbd: adb only
        // auto-connects to services it sees appear, and it had already seen these before it was
        // paired.
        if reannounce {
            for (_, info) in services.values() {
                if daemon.unregister(info.get_fullname()).is_ok() {
                    pending.push((Instant::now() + Duration::from_secs(1), info.clone()));
                }
            }
        }
        pending.retain(|(at, info)| {
            let due = Instant::now() >= *at;
            if due && services.values().any(|(_, i)| i.get_fullname() == info.get_fullname()) {
                let _ = daemon.register(info.clone());
            }
            !due
        });

        if announced.elapsed() >= REANNOUNCE_INTERVAL {
            // Registering a service again announces it again.
            for (_, info) in services.values() {
                let _ = daemon.register(info.clone());
            }
            announced = Instant::now();
        }
        std::thread::sleep(Duration::from_secs(1));
    }

    // Unregistering sends goodbyes for the services.
    for (_, info) in services.values() {
        if let Ok(done) = daemon.unregister(info.get_fullname()) {
            let _ = done.recv_timeout(Duration::from_secs(2));
        }
    }
    let _ = daemon.shutdown();
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::name_matches as matches;

    #[test]
    fn interface_patterns() {
        assert!(matches("usb*", "usb0"));
        assert!(matches("usb*", "usb12"));
        assert!(matches("usb*", "usb"));
        assert!(!matches("usb*", "wlan0"));
        assert!(!matches("usb*", "xusb0"));
        assert!(matches("usb0", "usb0"));
        assert!(!matches("usb0", "usb1"));
        assert!(matches("*0", "usb0"));
        assert!(matches("u*b*", "usb3"));
        assert!(!matches("u*b*1", "usb3"));
    }
}
