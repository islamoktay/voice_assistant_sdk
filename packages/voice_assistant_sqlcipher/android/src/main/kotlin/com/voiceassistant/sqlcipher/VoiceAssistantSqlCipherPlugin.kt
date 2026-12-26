package com.voiceassistant.sqlcipher

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import net.zetetic.database.sqlcipher.SQLiteDatabase

/**
 * Flutter plugin bridging Android SQLCipher encrypted SQLite operations for
 * [PlatformSqlCipherDatabase].
 */
class VoiceAssistantSqlCipherPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
  companion object {
    const val CHANNEL_NAME = "voice_assistant_sqlcipher/db"
  }

  private lateinit var channel: MethodChannel
  private var database: SQLiteDatabase? = null

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    System.loadLibrary("sqlcipher")
    channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
    channel.setMethodCallHandler(this)
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel.setMethodCallHandler(null)
    closeDatabase()
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    try {
      when (call.method) {
        "open" -> {
          val path = call.argument<String>("path")
          val key = call.argument<String>("key")
          if (path.isNullOrBlank() || key.isNullOrBlank()) {
            result.error("INVALID_ARGS", "path and key are required.", null)
            return
          }
          closeDatabase()
          File(path).parentFile?.mkdirs()
          database = SQLiteDatabase.openOrCreateDatabase(path, key, null, null)
          result.success(null)
        }
        "execute" -> {
          val db = database ?: run {
            result.error("NOT_OPEN", "Database is not open.", null)
            return
          }
          val sql = call.argument<String>("sql") ?: ""
          val args = call.argument<List<Any?>>("arguments") ?: emptyList()
          db.execSQL(sql, args.toTypedArray())
          result.success(null)
        }
        "query" -> {
          val db = database ?: run {
            result.error("NOT_OPEN", "Database is not open.", null)
            return
          }
          val sql = call.argument<String>("sql") ?: ""
          val args = (call.argument<List<Any?>>("arguments") ?: emptyList())
            .map { it?.toString() }
            .toTypedArray()
          val rows = mutableListOf<Map<String, Any?>>()
          db.rawQuery(sql, args).use { cursor ->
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
          result.success(rows)
        }
        "close" -> {
          closeDatabase()
          result.success(null)
        }
        else -> result.notImplemented()
      }
    } catch (e: Exception) {
      result.error("SQLCIPHER_ERROR", e.message, null)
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
