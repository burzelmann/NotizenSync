package de.thomas.notizensync.sync

import android.app.Activity
import android.nfc.NdefMessage
import android.nfc.NdefRecord
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.Ndef
import android.os.Bundle

object NfcPairingHelper {
    fun isSupported(activity: Activity): Boolean =
        NfcAdapter.getDefaultAdapter(activity) != null

    fun enableReadMode(activity: Activity, onUri: (String) -> Unit, onError: (String) -> Unit) {
        val adapter = NfcAdapter.getDefaultAdapter(activity) ?: run {
            onError("NFC auf diesem Gerät nicht verfügbar.")
            return
        }
        adapter.enableReaderMode(
            activity,
            { tag: Tag ->
                try {
                    val ndef = Ndef.get(tag) ?: throw IllegalStateException("Tag unterstützt kein NDEF.")
                    ndef.connect()
                    val msg = ndef.ndefMessage ?: throw IllegalStateException("NFC-Tag ist leer.")
                    ndef.close()
                    val uri = msg.records.firstNotNullOfOrNull { rec ->
                        rec.toUri()?.toString()?.takeIf { it.startsWith("notizensync://pair?") }
                            ?: String(rec.payload, Charsets.UTF_8).takeIf { it.contains("notizensync://pair?") }
                                ?.let { s -> s.substring(s.indexOf("notizensync://pair?")) }
                    } ?: throw IllegalStateException("Kein NotizenSync-Link auf dem NFC-Tag.")
                    activity.runOnUiThread {
                        adapter.disableReaderMode(activity)
                        onUri(uri)
                    }
                } catch (e: Exception) {
                    activity.runOnUiThread {
                        adapter.disableReaderMode(activity)
                        onError(e.message ?: "NFC-Lesefehler")
                    }
                }
            },
            NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_NFC_F,
            Bundle()
        )
    }

    fun enableWriteMode(activity: Activity, uri: String, onSuccess: () -> Unit, onError: (String) -> Unit) {
        val adapter = NfcAdapter.getDefaultAdapter(activity) ?: run {
            onError("NFC auf diesem Gerät nicht verfügbar.")
            return
        }
        adapter.enableReaderMode(
            activity,
            { tag: Tag ->
                try {
                    val ndef = Ndef.get(tag) ?: throw IllegalStateException("Tag unterstützt kein NDEF.")
                    ndef.connect()
                    val msg = NdefMessage(arrayOf(NdefRecord.createUri(uri)))
                    ndef.writeNdefMessage(msg)
                    ndef.close()
                    activity.runOnUiThread {
                        adapter.disableReaderMode(activity)
                        onSuccess()
                    }
                } catch (e: Exception) {
                    activity.runOnUiThread {
                        adapter.disableReaderMode(activity)
                        onError(e.message ?: "NFC-Schreibfehler")
                    }
                }
            },
            NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_NFC_F,
            Bundle()
        )
    }

    fun disable(activity: Activity) {
        runCatching { NfcAdapter.getDefaultAdapter(activity)?.disableReaderMode(activity) }
    }
}
