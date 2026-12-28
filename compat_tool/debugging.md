# Debugging

## Connecting adb

In SteamOS devmode, Lepton serves adb over TLS and publishes it via mDNS (`_adb-tls-connect._tcp`). Like on any
Android device, only hosts that paired with it may connect (`ro.adb.secure=1`). A stock adb server auto-connects to
TLS devices it has paired with, so after pairing once, `adb devices` shows the instance whenever it is running, with
no environment variable set. Pairing works like on any Android device, through wireless debugging, except that it
doesn't need Wi-Fi:

1. On the device, open Settings > System > Developer options > Wireless debugging (Developer options are on by
   default), switch it on and tap "Pair device with pairing code". For contexts that only show their app, run
   `lepton adb_pair <context>` to open that screen on top of the app.
2. On the host, pair with the code shown there:

```
adb mdns services                                      # find the *._adb-tls-pairing._tcp instance
adb pair android-<id>-lepton-<context> <code>
```

`adb pair <ip>:<port> <code>` works too. adb over TLS is on port 6555 and pairing on 7555 (or higher, depending on
the instance; override with `LEPTON_ADB_TLS_PORT` and `LEPTON_ADB_PAIRING_PORT`). The device shows up in `adb devices` within
a few seconds, and under "Paired devices" in Wireless debugging. The Wireless debugging switch only needs to be on
for pairing: paired hosts connect while it's off too.

`<id>` is derived from the machine's `/etc/machine-id`, so it is unique per device (e.g. per Steam Frame) and doesn't
change when the device is renamed. Pairing stores the guid `android-<id>` in the host's
`~/.android/adb_known_hosts.pb`, and the host's key in `~/.config/lepton/keys/adb_keys` on the device (instead of
`/data/misc/adb` in the container; Lepton mounts `~/.config/lepton` at `/lepton/config`), so pairings survive clearing
the baked data. All contexts on a device share the keys and start their names with the guid, so pairing with one
context is enough: the host auto-connects to every context on that device. As on any Android device, a pairing that
isn't used for 7 days expires, unless "Disable adb authorization timeout" is on in Developer options.

Instead of pairing, a host's key (`~/.android/adbkey.pub`) can also be added to that `adb_keys` directly, e.g. for
automated tests; then `adb connect <ip>:6555` works.

### Unencrypted adb over USB

In devkit mode, SteamOS sets up a network link over the USB cable to the development machine (`usb0` for the first
USB-C port, on which the device is `10.86.200.233`; `usbN` and `10.86.(200+N).233` for port N). On these links, and
only there, Lepton also serves unencrypted adb (`_adb._tcp`) on port 5555 (or higher, depending on the instance; override
with `LEPTON_ADB_PORT`), as it did before adb over TLS, and publishes it via mDNS as `_adb._tcp`:

```
adb connect 10.86.200.233:5555
```

As over USB, the device asks to "Allow USB debugging?" for a host whose key it doesn't have yet, and "Always allow"
stores the key with those of the paired hosts. `adb tcpip <port>` works as on any Android device. The port is only
forwarded from the device's addresses on those links, as they show up (with pesto(1)), and only published on them
(`LEPTON_ADB_USB_INTERFACES`, by default `usb*`), so over Wi-Fi and other networks adb is only served over TLS, to
paired hosts. (After `adb tcpip` to another port, that port is forwarded on
all networks, like any port that apps listen on.)

### Devmode only

Lepton serves adb (over TLS, and unencrypted adb over USB), publishes it via mDNS and allows wireless debugging without Wi-Fi only if
SteamOS devmode is enabled (`/etc/steamos-devkit-enabled` exists). Otherwise adbd doesn't listen on the network.

## Debugging lepton

If your game is not starting properly and it seems to be an issue with lepton, you can turn on lepton debugging via the LEPTON_DEBUG environment variable, e.g.:

LEPTON_DEBUG=true lepton start instance_or_application_name

## gdb

Launch a game (from UI or commandline) and run:
```
lepton gdb_attach instance_or_application_name
```

Then debug.

If you need to debug an early application startup issue you can launch the container via:

```
LEPTON_DEBUG_LAUNCH=true lepton start application_name
```

And then attach from another shell:
```
lepton gdb_attach instance_or_application_name
```

Then set breakpoints etc.

If the default gdb port (1337 or higher, depending on the instance) conflicts with something, you can specify an arbitrary port via the ```LEPTON_GDB_PORT``` environment variable, e.g.:

```
LEPTON_GDB_PORT=12345 lepton start application_name
```

And attaching:
```
lepton gdb_attach instance_or_application_name
```

NOTE: Specifying the port when attaching is optional since lepton stores the port, however it can be useful if gdbserver was started manually through ```lepton attach```.

## strace

lepton has builtin strace functionality:

```
LEPTON_STRACE=true lepton start application_name
```

Will record a strace and as soon as the game is stopped or cancelled, the above command will print the location of the strace capture.
NOTE: This will automatically strace from the beginning of the application start, similarly as LEPTON_DEBUG_LAUNCH=true for gdb.

# Backtraces from crashes

To obtain human readable backtraces debuginfod can be used.
If the device is put into developer mode, debuginfos will be fetched from DEBUGINFOD_URLS.
For applications that have debuginfo packages available (e.g. renderdoc, install renderdoc-android-apks-debug), this will automatically show the source lines within the backtrace in the logcat crash buffer.
For other applications, if symbols and sources are available, debuginfos can be placed into a folder (e.g. foo) and the sources into .debuginfod_client_cache/BUILDID/source##filename.txt with "/" replaced by ## then debuginfo can be launched like this:

```
debuginfod -F -p 8181 -R /path/to/foo
```

An example layout would be this:
```
foo/libart.so
```

```
~/.debuginfod_client_cache/0e343b04f5ac382f24bde7aacff6007d/source##art##runtime##art_method.cc
```

The buildid can be obtained via:

```
eu-readelf -n foo/libart.so
```

And make sure to launch lepton like so:

```
DEBUGINFOD_URLS="http://host.containers.internal:8181 ${DEBUGINFOD_URLS}" lepton start dev
```

Or set the environment variable in the launch options.

## VSCode

For information on how to debug via vscode, check the [vscode](vscode.md) section.

