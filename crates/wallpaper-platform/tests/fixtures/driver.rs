use std::{env, fs, path::PathBuf};
fn quote(value: &str) -> String {
    let mut result = String::from("\"");
    for c in value.chars() {
        match c {
            '"' => result.push_str("\\\""),
            '\\' => result.push_str("\\\\"),
            '\n' => result.push_str("\\n"),
            '\r' => result.push_str("\\r"),
            '\t' => result.push_str("\\t"),
            c if c < ' ' => result.push_str(&format!("\\u{:04x}", c as u32)),
            c => result.push(c),
        }
    }
    result.push('"');
    result
}
fn snapshot(image: &str, placement: &str) -> String {
    format!(
        r#"{{"schemaVersion":1,"adapter":"fixture","restoration":"exact","scope":"all","sharedOptions":{{"placement":{}}},"displays":[{{"id":"screen-1","imagePath":{},"options":{{}}}}]}}"#,
        quote(placement),
        quote(image)
    )
}
fn main() {
    let args: Vec<_> = env::args().collect();
    let operation = args.get(1).map(String::as_str).unwrap_or("");
    let data = PathBuf::from(env::var_os("STILL_PLATFORM_DRIVER_DATA").unwrap());
    let mode = fs::read_to_string(data.join("mode")).unwrap_or_default();
    fs::write(
        data.join("environment.json"),
        format!(
            "{{{}}}",
            [
                "HOME",
                "TMPDIR",
                "XDG_CONFIG_HOME",
                "STILL_PLATFORM_DRIVER_API",
                "STILL_PLATFORM_DRIVER_DATA",
                "SHOULD_NOT_LEAK_TOKEN"
            ]
            .iter()
            .map(|key| format!(
                "{}:{}",
                quote(key),
                env::var(key)
                    .map(|s| quote(&s))
                    .unwrap_or_else(|_| "null".into())
            ))
            .collect::<Vec<_>>()
            .join(",")
        ),
    )
    .unwrap();
    match operation {
        "probe" => {
            if mode == "timeout" {
                std::thread::sleep(std::time::Duration::from_secs(10));
            }
            if mode == "oversized" {
                print!("{}", "x".repeat(2 * 1024 * 1024));
                return;
            }
            println!(
                r#"{{"adapter":"fixture","desktop":true,"lockScreen":{},"perDisplay":true,"placements":["fill","fit","stretch","center","tile"]}}"#,
                mode == "escalate"
            );
        }
        "listDisplays" => println!(
            r#"[{{"id":"screen-1","name":"Left","width":1920,"height":1080,"scale":1,"isPrimary":true,"legacyIds":["0"]}},{{"id":"screen-2","name":"Right","width":3840,"height":2160,"scale":2,"isPrimary":false,"legacyIds":["1"]}}]"#
        ),
        "setDesktop" => {
            fs::write(
                data.join("last-set.json"),
                format!(
                    "[{}]",
                    args[1..]
                        .iter()
                        .map(|s| quote(s))
                        .collect::<Vec<_>>()
                        .join(",")
                ),
            )
            .unwrap();
            fs::write(data.join("state.json"), snapshot(&args[2], &args[3])).unwrap();
            if mode == "fail_set" {
                eprintln!("fixture rejected a partial native mutation");
                std::process::exit(7);
            }
            println!("null");
        }
        "currentDesktopWallpapers" => println!(r#"{{"screen-1":"baseline.jpg"}}"#),
        "currentDesktopState" => print!(
            "{}",
            fs::read_to_string(data.join("state.json"))
                .unwrap_or_else(|_| snapshot("baseline.jpg", "fit"))
        ),
        "restoreDesktopState" => {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                assert_eq!(
                    fs::metadata(&args[2]).unwrap().permissions().mode() & 0o777,
                    0o600
                );
            }
            fs::copy(&args[2], data.join("state.json")).unwrap();
            println!("null");
        }
        _ => {
            eprintln!("unknown fixture operation");
            std::process::exit(8);
        }
    }
}
