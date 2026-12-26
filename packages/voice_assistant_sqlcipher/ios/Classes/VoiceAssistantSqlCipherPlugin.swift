import Flutter
import Foundation
import SQLCipher

/// Flutter plugin bridging iOS SQLCipher encrypted SQLite operations for
/// `PlatformSqlCipherDatabase`.
public class VoiceAssistantSqlCipherPlugin: NSObject, FlutterPlugin {
  private static let channelName = "voice_assistant_sqlcipher/db"
  private var db: OpaquePointer?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = VoiceAssistantSqlCipherPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  deinit {
    closeDatabase()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "open":
      guard let path = args?["path"] as? String, !path.isEmpty,
            let key = args?["key"] as? String, !key.isEmpty else {
        result(FlutterError(code: "INVALID_ARGS", message: "path and key are required.", details: nil))
        return
      }
      do {
        try openDatabase(path: path, key: key)
        result(nil)
      } catch {
        result(FlutterError(code: "SQLCIPHER_ERROR", message: error.localizedDescription, details: nil))
      }
    case "execute":
      guard let sql = args?["sql"] as? String else {
        result(FlutterError(code: "INVALID_ARGS", message: "sql is required.", details: nil))
        return
      }
      let params = args?["arguments"] as? [Any?] ?? []
      do {
        try executeSql(sql: sql, arguments: params)
        result(nil)
      } catch {
        result(FlutterError(code: "SQLCIPHER_ERROR", message: error.localizedDescription, details: nil))
      }
    case "query":
      guard let sql = args?["sql"] as? String else {
        result(FlutterError(code: "INVALID_ARGS", message: "sql is required.", details: nil))
        return
      }
      let params = args?["arguments"] as? [Any?] ?? []
      do {
        let rows = try querySql(sql: sql, arguments: params)
        result(rows)
      } catch {
        result(FlutterError(code: "SQLCIPHER_ERROR", message: error.localizedDescription, details: nil))
      }
    case "close":
      closeDatabase()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func openDatabase(path: String, key: String) throws {
    closeDatabase()
    let dirURL = URL(fileURLWithPath: path).deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

    var handle: OpaquePointer?
    if sqlite3_open_v2(path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) != SQLITE_OK {
      let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
      if let handle = handle { sqlite3_close(handle) }
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }
    guard let opened = handle else {
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 2, userInfo: [NSLocalizedDescriptionKey: "Null database handle."])
    }
    let keyData = Data(key.utf8)
    let keyStatus = keyData.withUnsafeBytes { rawBuf in
      sqlite3_key(opened, rawBuf.baseAddress, Int32(rawBuf.count))
    }
    if keyStatus != SQLITE_OK {
      let msg = String(cString: sqlite3_errmsg(opened))
      sqlite3_close(opened)
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
    }
    db = opened
  }

  private func executeSql(sql: String, arguments: [Any?]) throws {
    guard let db = db else {
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 4, userInfo: [NSLocalizedDescriptionKey: "Database is not open."])
    }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 5, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }
    defer { sqlite3_finalize(statement) }
    try bindParameters(statement: statement, arguments: arguments)
    let step = sqlite3_step(statement)
    if step != SQLITE_DONE && step != SQLITE_ROW {
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 6, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }
  }

  private func querySql(sql: String, arguments: [Any?]) throws -> [[String: Any]] {
    guard let db = db else {
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 4, userInfo: [NSLocalizedDescriptionKey: "Database is not open."])
    }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
      throw NSError(domain: "VoiceAssistantSqlCipher", code: 5, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }
    defer { sqlite3_finalize(statement) }
    try bindParameters(statement: statement, arguments: arguments)

    var rows: [[String: Any]] = []
    let colCount = sqlite3_column_count(statement)
    while sqlite3_step(statement) == SQLITE_ROW {
      var row: [String: Any] = [:]
      for i in 0..<colCount {
        guard let namePtr = sqlite3_column_name(statement, i) else { continue }
        let colName = String(cString: namePtr)
        switch sqlite3_column_type(statement, i) {
        case SQLITE_NULL:
          row[colName] = NSNull()
        case SQLITE_INTEGER:
          row[colName] = sqlite3_column_int64(statement, i)
        case SQLITE_FLOAT:
          row[colName] = sqlite3_column_double(statement, i)
        case SQLITE_TEXT:
          if let textPtr = sqlite3_column_text(statement, i) {
            row[colName] = String(cString: textPtr)
          } else {
            row[colName] = ""
          }
        case SQLITE_BLOB:
          let length = Int(sqlite3_column_bytes(statement, i))
          if let blobPtr = sqlite3_column_blob(statement, i), length > 0 {
            row[colName] = FlutterStandardTypedData(bytes: Data(bytes: blobPtr, count: length))
          } else {
            row[colName] = FlutterStandardTypedData(bytes: Data())
          }
        default:
          row[colName] = NSNull()
        }
      }
      rows.append(row)
    }
    return rows
  }

  private func bindParameters(statement: OpaquePointer, arguments: [Any?]) throws {
    for (idx, raw) in arguments.enumerated() {
      let paramIndex = Int32(idx + 1)
      if raw == nil || raw is NSNull {
        sqlite3_bind_null(statement, paramIndex)
      } else if let boolVal = raw as? Bool {
        sqlite3_bind_int64(statement, paramIndex, boolVal ? 1 : 0)
      } else if let intVal = raw as? Int {
        sqlite3_bind_int64(statement, paramIndex, Int64(intVal))
      } else if let int64Val = raw as? Int64 {
        sqlite3_bind_int64(statement, paramIndex, int64Val)
      } else if let doubleVal = raw as? Double {
        sqlite3_bind_double(statement, paramIndex, doubleVal)
      } else if let strVal = raw as? String {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, paramIndex, strVal, -1, transient)
      } else if let typedData = raw as? FlutterStandardTypedData {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        typedData.data.withUnsafeBytes { rawBuf in
          _ = sqlite3_bind_blob(statement, paramIndex, rawBuf.baseAddress, Int32(rawBuf.count), transient)
        }
      }
    }
  }

  private func closeDatabase() {
    if let handle = db {
      sqlite3_close(handle)
      db = nil
    }
  }
}
