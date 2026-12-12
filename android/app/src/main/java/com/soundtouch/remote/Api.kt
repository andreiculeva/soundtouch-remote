package com.soundtouch.remote

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/** Where the mini PC service lives. Stored once, editable on the Speaker tab. */
class Store(context: Context) {
    private val prefs = context.getSharedPreferences("soundtouch", Context.MODE_PRIVATE)

    var server: String
        get() = prefs.getString("server", DEFAULT_SERVER) ?: DEFAULT_SERVER
        set(v) = prefs.edit().putString("server", v.trim().removeSuffix("/")).apply()

    companion object {
        const val DEFAULT_SERVER = "192.168.1.59:8098"
    }
}

class ApiException(message: String) : IOException(message)

/** JSON client for the mini PC service (server/stremote.py). Call from a background thread. */
class Api(private val store: Store) {

    private fun base(): String {
        val s = store.server
        return if (s.startsWith("http://") || s.startsWith("https://")) s else "http://$s"
    }

    private fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int): JSONObject {
        val conn = URL(base() + path).openConnection() as HttpURLConnection
        try {
            conn.requestMethod = method
            conn.connectTimeout = 4000
            conn.readTimeout = timeoutMs
            conn.setRequestProperty("Accept", "application/json")
            if (body != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                conn.outputStream.use { it.write(body.toString().toByteArray()) }
            }
            val code = conn.responseCode
            val stream = if (code >= 400) conn.errorStream else conn.inputStream
            val text = stream?.bufferedReader()?.use { it.readText() } ?: ""
            val json = try {
                JSONObject(text)
            } catch (e: Exception) {
                throw ApiException("Unexpected answer from ${store.server} (HTTP $code)")
            }
            if (code >= 400 || json.has("error")) {
                throw ApiException(json.optString("error", "HTTP $code"))
            }
            return json
        } catch (e: ApiException) {
            throw e
        } catch (e: IOException) {
            throw ApiException("Can't reach the mini PC at ${store.server} (${e.message ?: e.javaClass.simpleName})")
        } finally {
            conn.disconnect()
        }
    }

    fun get(path: String, timeoutMs: Int = 8000) = request("GET", path, null, timeoutMs)
    fun post(path: String, body: JSONObject, timeoutMs: Int = 15000) = request("POST", path, body, timeoutMs)

    // ---- calls ----
    fun info() = get("/api/info")
    fun speaker(): Speaker = Speaker.from(get("/api/speaker"))
    fun presets(): List<Slot> = Slot.list(get("/api/presets"))

    fun key(key: String) = post("/api/speaker/key", JSONObject().put("key", key))
    fun volume(v: Int) = post("/api/speaker/volume", JSONObject().put("value", v))
    fun bass(v: Int) = post("/api/speaker/bass", JSONObject().put("value", v))
    fun source(s: String) = post("/api/speaker/source", JSONObject().put("source", s))
    fun rename(name: String) = post("/api/speaker/name", JSONObject().put("name", name))
    fun setHost(host: String) = post("/api/speaker/host", JSONObject().put("host", host), 60000)
    fun discover(): List<Found> = Found.list(get("/api/discover", 30000))
    fun check(url: String): JSONObject = post("/api/check", JSONObject().put("url", url), 40000)

    fun search(q: String): List<Station> {
        val j = get("/api/search?q=" + URLEncoder.encode(q, "UTF-8"), 20000)
        val arr = j.optJSONArray("results") ?: JSONArray()
        return (0 until arr.length()).map { Station.from(arr.getJSONObject(it)) }
    }

    /** Sends all editable slots; the server only re-checks links that changed. */
    fun save(slots: List<Slot>): JSONObject {
        val arr = JSONArray()
        slots.filter { it.editable }.forEach {
            arr.put(JSONObject().put("n", it.n).put("url", it.url).put("label", it.label))
        }
        return post("/api/presets", JSONObject().put("slots", arr), 180000)
    }

    fun image(url: String): Bitmap? = try {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 4000
        conn.readTimeout = 6000
        conn.inputStream.use { BitmapFactory.decodeStream(it) }
    } catch (e: Exception) {
        null
    }
}

data class Slot(var n: Int, var url: String, var label: String, val present: Boolean, val editable: Boolean) {
    companion object {
        fun list(j: JSONObject): List<Slot> {
            val arr = j.optJSONArray("slots") ?: JSONArray()
            return (0 until arr.length()).map {
                val o = arr.getJSONObject(it)
                Slot(o.optInt("n"), o.optString("url"), o.optString("label"),
                    o.optBoolean("present"), o.optBoolean("editable"))
            }
        }
    }
}

data class Station(val name: String, val url: String, val codec: String, val bitrate: Int,
                   val country: String, val https: Boolean) {
    companion object {
        fun from(o: JSONObject) = Station(o.optString("name"), o.optString("url"), o.optString("codec"),
            o.optInt("bitrate"), o.optString("country"), o.optBoolean("https"))
    }
}

data class Found(val ip: String, val name: String, val type: String, val deviceId: String, val current: Boolean) {
    companion object {
        fun list(j: JSONObject): List<Found> {
            val arr = j.optJSONArray("speakers") ?: JSONArray()
            return (0 until arr.length()).map {
                val o = arr.getJSONObject(it)
                Found(o.optString("ip"), o.optString("name"), o.optString("type"),
                    o.optString("deviceId"), o.optBoolean("current"))
            }
        }
    }
}

data class Source(val source: String, val status: String, val label: String)

data class Speaker(
    val reachable: Boolean,
    val error: String,
    val host: String,
    val name: String,
    val type: String,
    val deviceId: String,
    val mac: String,
    val firmware: String,
    val ssid: String,
    val signal: String,
    val frequencyMHz: Int,
    val standby: Boolean,
    val source: String,
    val station: String,
    val track: String,
    val artist: String,
    val art: String,
    val playStatus: String,
    val preset: Int,
    val volume: Int,
    val mute: Boolean,
    val hasBass: Boolean,
    val bass: Int,
    val bassMin: Int,
    val bassMax: Int,
    val sources: List<Source>,
) {
    companion object {
        fun from(j: JSONObject): Speaker {
            val np = j.optJSONObject("nowPlaying")
            val b = j.optJSONObject("bass")
            val srcArr = j.optJSONArray("sources") ?: JSONArray()
            val sources = (0 until srcArr.length()).map {
                val o = srcArr.getJSONObject(it)
                Source(o.optString("source"), o.optString("status"), o.optString("label"))
            }
            return Speaker(
                reachable = j.optBoolean("reachable"),
                error = j.optString("error", ""),
                host = j.optString("host", ""),
                name = j.optString("name", ""),
                type = j.optString("type", ""),
                deviceId = j.optString("deviceId", ""),
                mac = j.optString("mac", ""),
                firmware = j.optString("firmware", ""),
                ssid = j.optString("ssid", ""),
                signal = j.optString("signal", ""),
                frequencyMHz = j.optInt("frequencyMHz", 0),
                standby = np?.optBoolean("standby", false) ?: true,
                source = np?.optString("source", "") ?: "",
                station = if (np == null) "" else np.optString("station", "").ifEmpty { np.optString("item", "") },
                track = np?.optString("track", "") ?: "",
                artist = np?.optString("artist", "") ?: "",
                art = np?.optString("art", "") ?: "",
                playStatus = np?.optString("playStatus", "") ?: "",
                preset = np?.optInt("preset", 0) ?: 0,
                volume = j.optInt("volume", 0),
                mute = j.optBoolean("mute", false),
                hasBass = b != null,
                bass = b?.optInt("value", 0) ?: 0,
                bassMin = b?.optInt("min", -9) ?: -9,
                bassMax = b?.optInt("max", 0) ?: 0,
                sources = sources,
            )
        }
    }
}
