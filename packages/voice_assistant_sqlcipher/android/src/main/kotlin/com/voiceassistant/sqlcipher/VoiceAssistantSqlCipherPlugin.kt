package com.voiceassistant.sqlcipher

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import net.zetetic.database.sqlcipher.SQLiteDatabase

/**
 * Flutter plugin bridging Android SQLCipher encrypted SQLite operations for
 * [PlatformSqlCipherDatabase].
 *
 * All database operations (including PBKDF2 key derivation inside `open`) run
 * on a dedicated single-thread executor so the Flutter UI thread is never
 * blocked.
 */
class VoiceAssistantSqlCipherPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
  companion object {
    const val CHANNEL_NAME = "voice_assistant_sqlcipher/db"
  }

  private val mainHandler = Handler(Looper.getMainLooper())
  private val dbExecutor = Executors.newSingleThreadExecutor()
  private lateinit var channel: MethodChannel
  private var database: SQLiteDatabase? = null

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    System.loadLibrary("sqlcipher")
    channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
    channel.setMethodCallHandler(this)
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel.setMethodCallHandler(null)
    dbExecutor.execute { closeDatabase() }
    dbExecutor.shutdown()
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "open" -> {
        val path = call.argument<String>("path")
        val key = call.argument<String>("key")
        if (path.isNullOrBlank() || key.isNullOrBlank()) {
          result.error("INVALID_ARGS", "path and key are required.", null)
          return
        }
        dbExecutor.execute {
          try {
            closeDatabase()
            File(path).parentFile?.mkdirs()
            database = SQLiteDatabase.openOrCreateDatabase(path, key, null, null)
            mainHandler.post { result.success(null) }
          } catch (e: Exception) {
            mainHandler.post { result.error("SQLCIPHER_ERROR", e.message, null) }
          }
        }
      }
      "execute" -> {
        val sql = call.argument<String>("sql") ?: ""
        val args = call.argument<List<Any?>>("arguments") ?: emptyList()
        dbExecutor.execute {
          try {
            val db = database ?: run {
              mainHandler.post { result.error("NOT_OPEN", "Database is not open.", null) }
              return@execute
            }
            if (args.isEmpty()) {
              db.execSQL(sql)
            } else {
              db.execSQL(sql, args.toTypedArray())
            }
            mainHandler.post { result.success(null) }
          } catch (e: Exception) {
            mainHandler.post { result.error("SQLCIPHER_ERROR", e.message, null) }
          }
        }
      }
      "query" -> {
        val sql = call.argument<String>("sql") ?: ""
        val args = call.argument<List<Any?>>("arguments") ?: emptyList()
        dbExecutor.execute {
          try {
            val db = database ?: run {
              mainHandler.post { result.error("NOT_OPEN", "Database is not open.", null) }
              return@execute
            }
            val rows = mutableListOf<Map<String, Any?>>()
            val cursorArgs: Array<Any?>? = if (args.isEmpty()) null else args.toTypedArray()
            db.rawQuery(sql, cursorArgs).use { cursor ->
              val columns = cursor.columnNames
              while (cursor.moveToNext()) {
                val row = HashMap<String, Any?>(columns.size)
                for (i in columns.indices) {
                  row[columns[i]] = when (cursor.getType(i)) {
                    android.database.Cursor.FIELD_TYPE_NULL -> null
                    android.database.Cursor.FIELD_TYPE_INTEGER -> cursor.getLong(i)
                    android.database.Cursor.FIELD_TYPE_FLOAT -> cursor.getDouble(i)
                    android.database.Cursor.FIELD_TYPE_STRING -> cursor.getString(i)
                    android.database.Cursor.FIELD_TYPE_BLOB -> cursor.getBlob(i)
                    else -> cursor.getString(i)
                  }
                }
                rows.add(row)
              }
            }
            mainHandler.post { result.success(rows) }
          } catch (e: Exception) {
            mainHandler.post { result.error("SQLCIPHER_ERROR", e.message, null) }
          }
        }
      }
      "close" -> {
        dbExecutor.execute {
          try {
            closeDatabase()
            mainHandler.post { result.success(null) }
          } catch (e: Exception) {
            mainHandler.post { result.error("SQLCIPHER_ERROR", e.message, null) }
          }
        }
      }
      else -> result.notImplemented()
    }
  }

  private fun closeDatabase() {
    try {
      database?.close()
    } catch (_: Exception) {
    } finally {
      database = null
    }
  }
}
