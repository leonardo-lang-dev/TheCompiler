# FFI boundary for the node's secrets, by section (runtime/secrets.c;
# docs/ai-http-driver-design.md HD-9). The storage is C because it lives
# as long as the process; opening the sealed file and splitting it into
# sections is Leonardo, in driver.secrets.
#
#   leo_secrets_put(name, json)   stores a section (driver.secrets.open)
#   leo_secrets_section(name)     a section's JSON, "" when there is none
#                                 (a driver reading its own secrets)
#   leo_secrets_count()           how many sections are loaded
module runtime.core.ffi.Secrets

public extern sync
    fn leo_secrets_put(name: String, value: String) -> ()
    fn leo_secrets_section(name: String) -> String
    fn leo_secrets_count() -> Int
