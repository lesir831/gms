import CTerminal
import Darwin
import Foundation

public enum PasswordPrompt {
    /// Caller must own a Console.session for the entire handoff.
    public static func invoke(_ executable: URL) -> (Int32, String) {
        var message = [CChar](repeating: 0, count: 4096)
        let rc = gms_password_helper(executable.path, &message, message.count)
        let bytes = message.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return (rc, String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // Invoked only by the foreground instance of the signed daemon executable.
    // No password field in IPC, process arguments, environment or JSON output.
    public static func run(save: (String) throws -> Void) -> Int32 {
        let console = Console()
        do {
            try console.session {
                var bytes = [UInt8](repeating: 0, count: 1024)
                defer { wipe(&bytes) }
                var used = 0
                var overflow = false
                var redraw = true
                var columns: Int32 = 0
                while true {
                    if redraw || gms_terminal_columns() != columns {
                        columns = gms_terminal_columns()
                        console.passwordField(filled: used > 0, tooLong: overflow)
                        redraw = false
                    }
                    let key = gms_terminal_byte(250)
                    switch key {
                    case -2: continue
                    case -1, 3, 4, 27: throw ConsoleError.interrupted
                    case 10, 13:
                        guard used > 0 else { throw ConsoleError.interrupted }
                        guard !overflow, let password = String(bytes: bytes.prefix(used), encoding: .utf8) else {
                            wipe(&bytes)
                            used = 0
                            overflow = false
                            redraw = true
                            continue
                        }
                        wipe(&bytes)
                        console.working("验证本机登录密码")
                        try save(password)
                        return
                    case 21:
                        wipe(&bytes)
                        used = 0
                        overflow = false
                        redraw = true
                    case 127, 8:
                        if !overflow, used > 0 {
                            repeat {
                                used -= 1
                                let continuation = bytes[used] & 0xC0 == 0x80
                                bytes[used] = 0
                                if !continuation { break }
                            } while used > 0
                            redraw = used == 0
                        }
                    case 32...255:
                        if used == bytes.count {
                            overflow = true
                            redraw = true
                        } else {
                            bytes[used] = UInt8(key)
                            used += 1
                            redraw = used == 1
                        }
                    default: break
                    }
                }
            }
            return 0
        } catch ConsoleError.interrupted {
            return 130
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 1
        }
    }

    private static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { gms_erase($0.baseAddress, $0.count) }
    }
}
