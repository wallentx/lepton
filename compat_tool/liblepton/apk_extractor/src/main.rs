use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use zip::result::ZipError;
use zip::ZipArchive;
use axmldecoder::{Element, Node};
use clap::{Arg, Command};
use sha2::{Digest, Sha256};

fn peel_element(n: &Node) -> Result<&Element, String> {
    match n {
        Node::Element(n) => return Ok(n),
        Node::Cdata(n) => Err(format!("Expected Element, found Cdata in {:?}", n)),
    }
}

fn filter_children<'a>(node: &'a Node, name: &'a str) -> Result<impl Iterator<Item = &'a Node>, String> {
    let node = peel_element(node)?;
    return Ok(node.get_children()
                  .iter()
                  .filter(move |n| match n {
                      Node::Element(e) => e.get_tag() == name,
                      Node::Cdata(_) => false,
                  }))
}

fn only_child<'a>(node: &'a Node, name: &'a str) -> Result<&'a Node, String> {
    let mut iter = filter_children(node, name)?;
    match (iter.next(), iter.next()) {
        (Some(first), None) => Ok(first),
        (None, _) => Err(format!("Expected one <{}> child, found none", name)),
        (Some(_), Some(_)) => Err(format!("Expected one <{}> child, found multiple", name)),
    }
}

fn read_xml(file_path: &str) -> Result<Vec<u8>, ZipError> {
    let file = File::open(file_path)?;
    let mut manifest_data = Vec::new();
    // First, try to load it as a `.zip`
    match ZipArchive::new(file) {
        Ok(mut zip) => {
            let mut manifest_file = zip.by_name("AndroidManifest.xml")?;
            manifest_file.read_to_end(&mut manifest_data)?;
        }
        Err(e) => {
            // If it's not a `.zip` file, if the filename ends in `.xml`, just read it in:
            if !file_path.ends_with(".xml") {
                return Err(e.into());
            }
            let mut file = File::open(file_path)?;
            file.read_to_end(&mut manifest_data)?;
        }
    };
    return Ok(manifest_data);
}

fn read_at(file: &mut File, offset: u64, buf: &mut [u8]) -> std::io::Result<()> {
    file.seek(SeekFrom::Start(offset))?;
    file.read_exact(buf)
}

fn u32_le(b: &[u8]) -> u32 {
    u32::from_le_bytes(b[..4].try_into().unwrap())
}

fn u64_le(b: &[u8]) -> u64 {
    u64::from_le_bytes(b[..8].try_into().unwrap())
}

// Finds the APK signing block (holding the v2/v3/... signatures), which sits
// directly in front of the zip central directory, and returns its
// `(start, end)` byte range. Returns `None` if the file has no signing block.
fn find_signing_block(file: &mut File) -> std::io::Result<Option<(u64, u64)>> {
    let len = file.metadata()?.len();

    // The end of central directory record is 22 bytes plus a comment of up to
    // 65535 bytes, so it has to be somewhere in the tail of the file.
    let tail_len = len.min(22 + 65535);
    if tail_len < 22 {
        return Ok(None);
    }
    let tail_start = len - tail_len;
    let mut tail = vec![0u8; tail_len as usize];
    read_at(file, tail_start, &mut tail)?;
    let eocd = match (0..=tail.len() - 22).rev().find(|&i| tail[i..i + 4] == *b"PK\x05\x06") {
        Some(i) => i,
        None => return Ok(None),
    };

    let mut cd_offset = u32_le(&tail[eocd + 16..]) as u64;
    if cd_offset == 0xFFFF_FFFF {
        // zip64: the real offset is in the zip64 end of central directory
        // record, which is found through the locator right before the EOCD.
        let eocd_offset = tail_start + eocd as u64;
        if eocd_offset < 20 {
            return Ok(None);
        }
        let mut locator = [0u8; 20];
        read_at(file, eocd_offset - 20, &mut locator)?;
        if locator[..4] != *b"PK\x06\x07" {
            return Ok(None);
        }
        let mut record = [0u8; 56];
        read_at(file, u64_le(&locator[8..]), &mut record)?;
        if record[..4] != *b"PK\x06\x06" {
            return Ok(None);
        }
        cd_offset = u64_le(&record[48..]);
    }

    // The signing block ends with its size (u64, not counting the leading
    // size field) followed by the 16 byte magic.
    if cd_offset < 24 {
        return Ok(None);
    }
    let mut footer = [0u8; 24];
    read_at(file, cd_offset - 24, &mut footer)?;
    if footer[8..] != *b"APK Sig Block 42" {
        return Ok(None);
    }
    let size = u64_le(&footer);
    let start = match cd_offset.checked_sub(size).and_then(|v| v.checked_sub(8)) {
        Some(start) => start,
        None => return Ok(None),
    };

    // The block also starts with the same size, check that they match.
    let mut header = [0u8; 8];
    read_at(file, start, &mut header)?;
    if u64_le(&header) != size {
        return Ok(None);
    }
    return Ok(Some((start, cd_offset)));
}

// Prints the sha256 of the APK signing block. Since the signing block contains
// the digests of all the other contents of the apk, it changes whenever the
// apk does, so there's no need to read through the whole (potentially huge)
// file. Falls back to hashing the whole file if there is no signing block.
fn apk_hash(file_path: &str) -> std::io::Result<String> {
    let mut file = File::open(file_path)?;
    let (start, end) = match find_signing_block(&mut file) {
        Ok(Some(range)) => range,
        _ => (0, file.metadata()?.len()),
    };
    file.seek(SeekFrom::Start(start))?;
    let mut hasher = Sha256::new();
    std::io::copy(&mut (&mut file).take(end - start), &mut hasher)?;
    return Ok(format!("{:x}", hasher.finalize()));
}

fn vprint(msg: String, verbose: bool) {
    if verbose {
        println!("{}", msg);
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Define the CLI
    let matches = Command::new("apk-info-extractor")
        .version("1.0")
        .about("Extracts information from the AndroidManifest.xml in .apk files")
        .arg(
            Arg::new("apk")
                .help("Path to the APK file")
                .required(true)
                .index(1),
        )
        .arg(
            Arg::new("print-app-id")
                 .long("print-app-id")
                 .help("Print the app id")
                 .action(clap::ArgAction::SetTrue),
        )
        .arg(
            Arg::new("print-activity-name")
                 .long("print-activity-name")
                 .help("Print the activity name")
                 .action(clap::ArgAction::SetTrue)
        )
        .arg(
            Arg::new("print-app-version")
                 .long("print-app-version")
                 .help("Print the app version")
                 .action(clap::ArgAction::SetTrue)
        )
        .arg(
            Arg::new("print-min-sdk-version")
                 .long("print-min-sdk-version")
                 .help("Print the minimum sdk version")
                 .action(clap::ArgAction::SetTrue)
        )
        .arg(
            Arg::new("print-app-hash")
                 .long("print-app-hash")
                 .help("Print the sha256 of the apk signing block (or of the whole file if it has none)")
                 .action(clap::ArgAction::SetTrue)
        )
        .arg(
            Arg::new("verbose")
                .short('v')
                .long("verbose")
                .help("Enable verbose output")
                .action(clap::ArgAction::SetTrue)
        )
        .get_matches();

    let apk_path = matches.get_one::<String>("apk").unwrap();
    let print_app_id = matches.get_flag("print-app-id");
    let print_activity_name = matches.get_flag("print-activity-name");
    let print_app_version = matches.get_flag("print-app-version");
    let print_min_sdk_version = matches.get_flag("print-min-sdk-version");
    let print_app_hash = matches.get_flag("print-app-hash");
    let verbose = matches.get_flag("verbose");

    if !print_activity_name && !print_app_id && !print_app_version && !print_min_sdk_version && !print_app_hash {
        return Err("Must provide one of --print-app-id, --print-activity-name, --print-app-version, --print-min-sdk-version, --print-app-hash!".into())
    }

    // When combining flags, values are printed one per line in this order:
    // app id, app hash, app version, min sdk version, activity name.
    // The activity name comes last since it is omitted if none is found.

    // The hash doesn't need the manifest, so don't parse it if that's all we want
    if print_app_hash && !print_activity_name && !print_app_id && !print_app_version && !print_min_sdk_version {
        println!("{}", apk_hash(apk_path)?);
        return Ok(());
    }

    // Support running on either an `.apk` or a `.xml` file directly
    let manifest_data = read_xml(apk_path)?;

    // Use `axmldecoder` to parse the input binary XML file
    let xml = axmldecoder::parse(&manifest_data)?;
    let manifest = xml.get_root().as_ref().unwrap();

    // Get package name from top-level manifest element
    let package_name = &peel_element(manifest)?.get_attributes()["package"];
    if print_app_id {
        println!("{}", package_name);
    }

    if print_app_hash {
        println!("{}", apk_hash(apk_path)?);
    }

    // Get versionCode from top-level manifest element
    let app_version = peel_element(manifest)?.get_attributes().get("android:versionCode").map(|s| s.as_str());
    if print_app_version {
        println!("{}", app_version.unwrap_or("none"));
    }

    // Search for launchable activity
    let application = only_child(manifest, "application")?;
    let activities = filter_children(application, "activity")?;
    // `uses-sdk` is optional (e.g. apktool-decoded manifests move it to apktool.yml)
    let uses_sdk = filter_children(manifest, "uses-sdk")?.next();

    // Get the minimum sdk version from the uses-sdk element
    let min_sdk_version = match uses_sdk {
        Some(uses_sdk) => peel_element(uses_sdk)?.get_attributes().get("android:minSdkVersion").map(|s| s.as_str()),
        None => None,
    };
    if print_min_sdk_version {
        println!("{}", min_sdk_version.unwrap_or("none"));
    }

    // Pick the activity to launch, ranked by the categories on its MAIN intent filter
    // (lower is better). This mirrors `PackageManager.getLaunchIntentForPackage()`, which
    // accepts both MAIN+LAUNCHER and MAIN+INFO, and finally falls back to any MAIN filter.
    const RANK_LAUNCHER: u8 = 0;
    const RANK_INFO: u8 = 1;
    const RANK_MAIN: u8 = 2;
    let mut best_activity: Option<(u8, &String)> = None;

    'activities: for activity in activities {
        // If we can't find an activity name, continue
        let activity_name = match peel_element(activity)?.get_attributes().get("android:name") {
            Some(name) => name,
            None => {
                vprint(format!("Skipping activity {:?} due to no 'android:name'", peel_element(activity)?), verbose);
                continue
            },
        };

        // Iterate over all `intent-filter` tags
        let intent_filters = match filter_children(activity, "intent-filter") {
            Ok(intent_filters) => intent_filters,
            Err(e) => {
                vprint(format!("Skipping activity {:?} due to no 'intent-filter' child: {}", activity_name, e), verbose);
                continue
            },
        };
        for intent_filter in intent_filters {
            // Find `action` and `catgeory` tags:
            let actions = match filter_children(intent_filter, "action") {
                Ok(actions) => actions,
                Err(e) => {
                    vprint(format!("Skipping intent_filter {:?} in activity {:?} due to no 'action' children for intent-filter: {}", intent_filter, activity_name, e), verbose);
                    continue
                },
            };
            let categories = match filter_children(intent_filter, "category") {
                Ok(categories) => categories,
                Err(e) => {
                    vprint(format!("Skipping intent_filter {:?} activity {:?} due to no 'category' children for intent-filter: {}", intent_filter, activity_name, e), verbose);
                    continue
                },
            };

            fn get_any_matching_attribute<'a>(nodes: impl Iterator<Item = &'a Node>, key: &str, val: &str) -> Result<bool, String> {
                for node in nodes {
                    match peel_element(node)?.get_attributes().get(key) {
                        Some(key_val) => {
                            if key_val == val {
                                return Ok(true);
                            }
                        }
                        None => continue,
                    }
                }
                return Ok(false);
            }

            if !get_any_matching_attribute(actions, "android:name", "android.intent.action.MAIN")? {
                vprint(format!("Skipping intent_filter {:?} in activity {:?} due to no 'android.intent.action.MAIN' action", intent_filter, activity_name), verbose);
                continue;
            }

            let categories: Vec<&Node> = categories.collect();
            let rank = if get_any_matching_attribute(categories.iter().copied(), "android:name", "android.intent.category.LAUNCHER")? {
                RANK_LAUNCHER
            } else if get_any_matching_attribute(categories.iter().copied(), "android:name", "android.intent.category.INFO")? {
                RANK_INFO
            } else {
                RANK_MAIN
            };
            vprint(format!("Found 'android.intent.action.MAIN' intent_filter in activity {:?} with rank {} (0 = LAUNCHER, 1 = INFO, 2 = MAIN only)", activity_name, rank), verbose);

            // Keep the first activity of the best rank seen so far
            if best_activity.map_or(true, |(best_rank, _)| rank < best_rank) {
                best_activity = Some((rank, activity_name));
            }

            // Nothing beats a launcher activity, no need to look further
            if rank == RANK_LAUNCHER {
                break 'activities;
            }
        }
    }

    if print_activity_name {
        if let Some((_, name)) = best_activity {
            println!("{}", name);
        }
    }
    return Ok(());
}
