package com.bluebubbles.messaging.services.system

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import android.telephony.SmsManager
import android.telephony.SmsMessage
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import android.util.Base64
import android.util.Log
import androidx.core.content.ContextCompat
import com.bluebubbles.messaging.Constants
import com.bluebubbles.messaging.models.MethodCallHandlerImpl
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Handles automatic Apple SMS Phone Number Registration (PNR) collection on Android:
 *  - `pnr-get-sim-info`: reads active SIM MCC/MNC, carrier name, and (when permitted) phone number
 *  - `pnr-sms-send-and-wait`: optionally sends `REG-REQ?v=3;t=...;r=...` to the carrier gateway
 *    and listens on DATA_SMS_RECEIVED (all ports), SMS_RECEIVED, and SMS inbox fallback for
 *    `REG-RESP?...`
 *  - `pnr-sms-scan-inbox`: scans recent SMS inbox rows for an already-arrived `REG-RESP?...`
 *  - `pnr-sms-cancel`: cancels any active collector and unregisters its receivers
 *
 * Uses only public Android telephony APIs and the public REG-REQ/REG-RESP SMS format.
 */
object PnrSmsCollector {
    private const val ACTION_SENT = "com.bluebubbles.messaging.PNR_SMS_SENT"
    private const val DEFAULT_TIMEOUT_MS = 90_000L
    private const val INBOX_POLL_INTERVAL_MS = 2_000L
    private const val INBOX_LOOKBACK_SLOP_MS = 5_000L
    private const val SCAN_LOOKBACK_MS = 10 * 60_000L
    private val random = SecureRandom()

    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeSession: ActiveSession? = null

    private class ActiveSession(
        val appContext: Context,
        val result: MethodChannel.Result,
        val expectedRequestId: String?,
        val startTimeMs: Long,
        val completed: AtomicBoolean = AtomicBoolean(false),
        val receivers: MutableList<BroadcastReceiver> = mutableListOf(),
        var timeoutRunnable: Runnable? = null,
        var pollRunnable: Runnable? = null,
    )

    fun cancelActive(reason: String = "Cancelled by user") {
        val session = synchronized(lock) {
            val current = activeSession
            activeSession = null
            current
        } ?: return

        if (session.completed.compareAndSet(false, true)) {
            cleanupSession(session)
            mainHandler.post {
                session.result.error("CANCELLED", reason, null)
            }
        }
    }

    private fun finishSuccess(session: ActiveSession, payload: Map<String, Any?>) {
        if (!session.completed.compareAndSet(false, true)) return
        synchronized(lock) {
            if (activeSession === session) activeSession = null
        }
        cleanupSession(session)
        mainHandler.post { session.result.success(payload) }
    }

    private fun finishError(session: ActiveSession, code: String, message: String) {
        if (!session.completed.compareAndSet(false, true)) return
        synchronized(lock) {
            if (activeSession === session) activeSession = null
        }
        cleanupSession(session)
        mainHandler.post { session.result.error(code, message, null) }
    }

    private fun cleanupSession(session: ActiveSession) {
        session.timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        session.pollRunnable?.let { mainHandler.removeCallbacks(it) }
        for (receiver in session.receivers) {
            try {
                session.appContext.unregisterReceiver(receiver)
            } catch (_: IllegalArgumentException) {
                // Already unregistered
            }
        }
        session.receivers.clear()
    }

    fun hasPermission(context: Context, permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    private fun registerDynamicReceiver(
        context: Context,
        receiver: BroadcastReceiver,
        filter: IntentFilter,
        exported: Boolean,
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val flag = if (exported) Context.RECEIVER_EXPORTED else Context.RECEIVER_NOT_EXPORTED
            context.registerReceiver(receiver, filter, flag)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(receiver, filter)
        }
    }

    @SuppressLint("MissingPermission", "HardwareIds")
    fun getSimInfo(context: Context): Map<String, Any?> {
        val appContext = context.applicationContext
        val hasPhoneState = hasPermission(appContext, Manifest.permission.READ_PHONE_STATE)
        val hasPhoneNumbers = hasPermission(appContext, Manifest.permission.READ_PHONE_NUMBERS)
        val hasReadSms = hasPermission(appContext, Manifest.permission.READ_SMS)

        val sims = mutableListOf<Map<String, Any?>>()
        if (hasPhoneState) {
            val subManager = appContext.getSystemService(SubscriptionManager::class.java)
            val activeSubs = try {
                subManager?.activeSubscriptionInfoList.orEmpty()
            } catch (_: SecurityException) {
                emptyList()
            }
            for (sub in activeSubs) {
                val mccMnc = buildMccMnc(
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) sub.mccString else null,
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) sub.mncString else null,
                    @Suppress("DEPRECATION") sub.mcc,
                    @Suppress("DEPRECATION") sub.mnc,
                )
                val number = if (hasPhoneNumbers || hasReadSms) {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && subManager != null) {
                            subManager.getPhoneNumber(sub.subscriptionId).takeIf { it.isNotBlank() }
                        } else {
                            @Suppress("DEPRECATION")
                            sub.number?.takeIf { it.isNotBlank() }
                        }
                    } catch (_: SecurityException) {
                        null
                    }
                } else {
                    null
                }
                sims.add(
                    mapOf(
                        "subscriptionId" to sub.subscriptionId,
                        "simSlotIndex" to sub.simSlotIndex,
                        "carrierName" to (sub.carrierName?.toString() ?: sub.displayName?.toString() ?: ""),
                        "mccMnc" to mccMnc,
                        "phoneNumber" to (number ?: ""),
                    ),
                )
            }
        }

        val telephony = appContext.getSystemService(TelephonyManager::class.java)
        val fallbackMccMnc = telephony?.simOperator?.takeIf { it.length >= 5 }
            ?: telephony?.networkOperator?.takeIf { it.length >= 5 }
            ?: ""
        val fallbackCarrier = telephony?.simOperatorName ?: telephony?.networkOperatorName ?: ""
        val fallbackNumber = if (hasPhoneNumbers || hasReadSms) {
            try {
                @Suppress("DEPRECATION")
                telephony?.line1Number?.takeIf { it.isNotBlank() } ?: ""
            } catch (_: SecurityException) {
                ""
            }
        } else {
            ""
        }

        val primary = sims.firstOrNull()
        return mapOf(
            "hasPhoneState" to hasPhoneState,
            "hasPhoneNumbers" to (hasPhoneNumbers || hasReadSms),
            "mccMnc" to ((primary?.get("mccMnc") as? String)?.ifEmpty { fallbackMccMnc } ?: fallbackMccMnc),
            "carrierName" to ((primary?.get("carrierName") as? String)?.ifEmpty { fallbackCarrier } ?: fallbackCarrier),
            "phoneNumber" to ((primary?.get("phoneNumber") as? String)?.ifEmpty { fallbackNumber } ?: fallbackNumber),
            "subscriptionId" to primary?.get("subscriptionId"),
            "sims" to sims,
        )
    }

    private fun buildMccMnc(mccStr: String?, mncStr: String?, mccInt: Int, mncInt: Int): String {
        if (!mccStr.isNullOrBlank() && !mncStr.isNullOrBlank()) return mccStr + mncStr
        if (mccInt <= 0 || mncInt < 0) return ""
        return String.format("%03d%02d", mccInt, mncInt)
    }

    fun startSendAndWait(
        context: Context,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val appContext = context.applicationContext
        val sendSms = call.argument<Boolean>("sendSms") ?: true
        val gateway = call.argument<String>("gateway")?.trim().orEmpty()
        val pushTokenHex = call.argument<String>("pushTokenHex")?.trim()?.uppercase().orEmpty()
        val requestedId = call.argument<String>("requestId")?.trim()?.takeIf { it.isNotEmpty() }
        val subscriptionId = call.argument<Int>("subscriptionId")
        val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: DEFAULT_TIMEOUT_MS)
            .coerceIn(10_000L, 300_000L)

        if (!hasPermission(appContext, Manifest.permission.RECEIVE_SMS)) {
            result.error("PERMISSION_DENIED", "RECEIVE_SMS permission is required to capture REG-RESP.", null)
            return
        }
        if (sendSms && !hasPermission(appContext, Manifest.permission.SEND_SMS)) {
            result.error("PERMISSION_DENIED", "SEND_SMS permission is required to send REG-REQ.", null)
            return
        }
        if (sendSms) {
            if (gateway.isEmpty()) {
                result.error("INVALID_ARGS", "Carrier SMS gateway number is required.", null)
                return
            }
            if (pushTokenHex.isEmpty() || pushTokenHex.length % 2 != 0 || !pushTokenHex.all { it.isDigit() || it in 'A'..'F' }) {
                result.error("INVALID_ARGS", "pushTokenHex must be a non-empty even-length hex string.", null)
                return
            }
        }

        cancelActive("Replaced by a new PNR collection request")

        val requestId = requestedId ?: (100_000_000 + random.nextInt(Int.MAX_VALUE - 100_000_000)).toString()
        val expectedId = if (sendSms || requestedId != null) requestId else null
        val startTimeMs = System.currentTimeMillis()
        val session = ActiveSession(
            appContext = appContext,
            result = result,
            expectedRequestId = expectedId,
            startTimeMs = startTimeMs,
        )

        synchronized(lock) {
            activeSession = session
        }

        val dataSmsReceiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val payload = extractDataSmsText(intent) ?: return
                Log.d(Constants.logTag, "PnrSmsCollector received DATA_SMS candidate (${payload.length} chars)")
                handleCandidateMessage(session, payload, "data_sms")
            }
        }

        val textSmsReceiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val payload = extractTextSmsBody(intent) ?: return
                Log.d(Constants.logTag, "PnrSmsCollector received SMS_RECEIVED candidate (${payload.length} chars)")
                handleCandidateMessage(session, payload, "sms")
            }
        }

        try {
            // Omitting host/port with scheme "sms" listens for binary/data SMS on all ports.
            val dataFilter = IntentFilter("android.intent.action.DATA_SMS_RECEIVED").apply {
                addDataScheme("sms")
                priority = IntentFilter.SYSTEM_HIGH_PRIORITY
            }
            registerDynamicReceiver(appContext, dataSmsReceiver, dataFilter, exported = true)
            session.receivers.add(dataSmsReceiver)

            val smsFilter = IntentFilter(Telephony.Sms.Intents.SMS_RECEIVED_ACTION).apply {
                priority = IntentFilter.SYSTEM_HIGH_PRIORITY
            }
            registerDynamicReceiver(appContext, textSmsReceiver, smsFilter, exported = true)
            session.receivers.add(textSmsReceiver)
        } catch (e: Exception) {
            finishError(session, "RECEIVER_ERROR", "Failed to register SMS receiver: ${e.message}")
            return
        }

        val timeoutRunnable = Runnable {
            finishError(
                session,
                "TIMEOUT",
                "Timed out waiting for carrier REG-RESP SMS. Ensure your plan allows international/short-code SMS and check your Messages app.",
            )
        }
        session.timeoutRunnable = timeoutRunnable
        mainHandler.postDelayed(timeoutRunnable, timeoutMs)

        // Fallback inbox polling in case the carrier delivered REG-RESP as a regular SMS
        // before our dynamic receiver fired or another app intercepted the broadcast.
        if (hasPermission(appContext, Manifest.permission.READ_SMS)) {
            val pollRunnable = object : Runnable {
                override fun run() {
                    if (session.completed.get()) return
                    val match = scanInboxSince(appContext, session.startTimeMs - INBOX_LOOKBACK_SLOP_MS, session.expectedRequestId)
                    if (match != null) {
                        finishSuccess(session, match)
                        return
                    }
                    mainHandler.postDelayed(this, INBOX_POLL_INTERVAL_MS)
                }
            }
            session.pollRunnable = pollRunnable
            mainHandler.postDelayed(pollRunnable, INBOX_POLL_INTERVAL_MS)
        }

        if (sendSms) {
            val sentAction = "$ACTION_SENT.$requestId"
            val sentReceiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context?, intent: Intent?) {
                    when (resultCode) {
                        Activity.RESULT_OK -> {
                            Log.d(Constants.logTag, "PnrSmsCollector REG-REQ SMS sent successfully")
                        }
                        else -> {
                            val reason = smsSendErrorReason(resultCode)
                            finishError(session, "SEND_FAILED", "Failed to send REG-REQ SMS: $reason")
                        }
                    }
                }
            }
            try {
                registerDynamicReceiver(appContext, sentReceiver, IntentFilter(sentAction), exported = false)
                session.receivers.add(sentReceiver)

                val sentIntent = PendingIntent.getBroadcast(
                    appContext,
                    requestId.hashCode(),
                    Intent(sentAction).setPackage(appContext.packageName),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                val body = "REG-REQ?v=3;t=$pushTokenHex;r=$requestId"
                val smsManager = resolveSmsManager(appContext, subscriptionId)
                smsManager.sendTextMessage(gateway, null, body, sentIntent, null)
                Log.i(Constants.logTag, "PnrSmsCollector sent REG-REQ (r=$requestId) to gateway $gateway")
            } catch (e: SecurityException) {
                finishError(session, "PERMISSION_DENIED", "SMS send denied by system: ${e.message}")
            } catch (e: Exception) {
                finishError(session, "SEND_FAILED", "Failed to send REG-REQ SMS: ${e.message}")
            }
        }
    }

    private fun resolveSmsManager(context: Context, subscriptionId: Int?): SmsManager {
        val base = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(SmsManager::class.java)
        } else {
            @Suppress("DEPRECATION")
            SmsManager.getDefault()
        }
        return if (subscriptionId != null && subscriptionId >= 0) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                base.createForSubscriptionId(subscriptionId)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getSmsManagerForSubscriptionId(subscriptionId)
            }
        } else {
            base
        }
    }

    private fun smsSendErrorReason(code: Int): String = when (code) {
        SmsManager.RESULT_ERROR_GENERIC_FAILURE -> "Generic carrier/radio failure (code $code)"
        SmsManager.RESULT_ERROR_NO_SERVICE -> "No cellular service"
        SmsManager.RESULT_ERROR_NULL_PDU -> "Null PDU"
        SmsManager.RESULT_ERROR_RADIO_OFF -> "Cellular radio is off (check Airplane Mode)"
        SmsManager.RESULT_ERROR_SHORT_CODE_NOT_ALLOWED -> "Short-code/premium SMS blocked by carrier or Android setting"
        SmsManager.RESULT_ERROR_SHORT_CODE_NEVER_ALLOWED -> "Short-code/premium SMS permanently denied in Android settings"
        SmsManager.RESULT_ERROR_LIMIT_EXCEEDED -> "SMS rate limit exceeded"
        else -> "Error code $code"
    }

    private fun extractDataSmsText(intent: Intent?): String? {
        if (intent == null) return null
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (!messages.isNullOrEmpty()) {
            val sb = StringBuilder()
            for (msg in messages) {
                val userData = msg.userData
                if (userData != null && userData.isNotEmpty()) {
                    sb.append(String(userData, StandardCharsets.ISO_8859_1))
                } else {
                    msg.messageBody?.let { sb.append(it) }
                }
            }
            if (sb.isNotEmpty()) return sb.toString()
        }

        @Suppress("DEPRECATION")
        val rawPdus = intent.extras?.get("pdus") as? Array<*> ?: return null
        val format = intent.getStringExtra("format")
        val sb = StringBuilder()
        for (pdu in rawPdus) {
            val bytes = pdu as? ByteArray ?: continue
            val sms = SmsMessage.createFromPdu(bytes, format) ?: continue
            val userData = sms.userData
            if (userData != null && userData.isNotEmpty()) {
                sb.append(String(userData, StandardCharsets.ISO_8859_1))
            } else {
                sms.messageBody?.let { sb.append(it) }
            }
        }
        return sb.toString().takeIf { it.isNotEmpty() }
    }

    private fun extractTextSmsBody(intent: Intent?): String? {
        if (intent == null) return null
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return null
        val sb = StringBuilder()
        for (msg in messages) {
            msg.messageBody?.let { sb.append(it) }
        }
        return sb.toString().takeIf { it.isNotEmpty() }
    }

    private fun handleCandidateMessage(session: ActiveSession, raw: String, source: String) {
        val parsed = parseRegResp(raw, source) ?: return
        val expected = session.expectedRequestId
        val received = parsed["requestId"] as? String
        if (!expected.isNullOrEmpty() && !received.isNullOrEmpty() && received != expected) {
            Log.d(Constants.logTag, "PnrSmsCollector ignoring REG-RESP with mismatched r=$received (expected $expected)")
            return
        }
        finishSuccess(session, parsed)
    }

    fun scanInboxRecent(context: Context, lookbackMs: Long = SCAN_LOOKBACK_MS): Map<String, Any?>? {
        val appContext = context.applicationContext
        if (!hasPermission(appContext, Manifest.permission.READ_SMS)) return null
        return scanInboxSince(appContext, System.currentTimeMillis() - lookbackMs, null)
    }

    private fun scanInboxSince(
        context: Context,
        minTimestampMs: Long,
        expectedRequestId: String?,
    ): Map<String, Any?>? {
        val uri = Uri.parse("content://sms/inbox")
        return try {
            context.contentResolver.query(
                uri,
                arrayOf("body", "date"),
                "date >= ? AND body LIKE ?",
                arrayOf(minTimestampMs.toString(), "%REG-RESP?%"),
                "date DESC",
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val body = cursor.getString(0) ?: continue
                    val parsed = parseRegResp(body, "inbox") ?: continue
                    val received = parsed["requestId"] as? String
                    if (!expectedRequestId.isNullOrEmpty() && !received.isNullOrEmpty() && received != expectedRequestId) {
                        continue
                    }
                    return parsed
                }
                null
            }
        } catch (_: SecurityException) {
            null
        } catch (e: Exception) {
            Log.w(Constants.logTag, "PnrSmsCollector inbox scan failed: ${e.message}")
            null
        }
    }

    /**
     * Parses `REG-RESP?v=3;r=<id>;n=<e164>;s=<hex_sig>` from possibly prefixed binary/text SMS data.
     */
    internal fun parseRegResp(raw: String, source: String): Map<String, Any?>? {
        val idx = raw.indexOf("REG-RESP?")
        if (idx < 0) return null
        val payload = raw.substring(idx + "REG-RESP?".length).trim()
        // Keep printable ASCII and CR/LF up to the first non-text control byte after the payload.
        val clean = payload.takeWhile { it.code in 0x20..0x7E || it == '\n' || it == '\r' }.trim()
        if (clean.isEmpty()) return null

        val fields = mutableMapOf<String, String>()
        // Split on ';' or whitespace while preserving carrier-wrapped continuation chunks of s=.
        val normalized = clean.replace(Regex("\\s+"), ";")
        var lastKey: String? = null
        for (part in normalized.split(";")) {
            val trimmed = part.trim()
            if (trimmed.isEmpty()) continue
            val eq = trimmed.indexOf('=')
            if (eq > 0) {
                val key = trimmed.substring(0, eq).trim().lowercase()
                val value = trimmed.substring(eq + 1).trim()
                if (key.isNotEmpty() && value.isNotEmpty()) {
                    fields[key] = value
                    lastKey = key
                }
            } else if (lastKey == "s" && trimmed.all { it.isDigit() || it in 'A'..'F' || it in 'a'..'f' }) {
                fields["s"] = (fields["s"] ?: "") + trimmed
            }
        }

        val sigRaw = fields["s"] ?: return null
        val sigBytes = decodeHexOrBase64(sigRaw) ?: return null
        val sigB64 = Base64.encodeToString(sigBytes, Base64.NO_WRAP)

        return mapOf(
            "raw" to ("REG-RESP?$clean"),
            "version" to (fields["v"] ?: ""),
            "requestId" to (fields["r"] ?: ""),
            "phoneNumber" to (fields["n"] ?: ""),
            "signatureB64" to sigB64,
            "source" to source,
        )
    }

    private fun decodeHexOrBase64(input: String): ByteArray? {
        val compact = input.replace(Regex("\\s+"), "")
        if (compact.isEmpty()) return null
        if (compact.length % 2 == 0 && compact.all { it.isDigit() || it in 'A'..'F' || it in 'a'..'f' }) {
            return ByteArray(compact.length / 2) { i ->
                compact.substring(i * 2, i * 2 + 2).toInt(16).toByte()
            }
        }
        return try {
            Base64.decode(compact, Base64.DEFAULT).takeIf { it.isNotEmpty() }
        } catch (_: IllegalArgumentException) {
            null
        }
    }
}

class PnrGetSimInfoHandler : MethodCallHandlerImpl() {
    companion object {
        const val tag: String = "pnr-get-sim-info"
    }

    override fun handleMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
        context: Context,
    ) {
        result.success(PnrSmsCollector.getSimInfo(context))
    }
}

class PnrSmsSendAndWaitHandler : MethodCallHandlerImpl() {
    companion object {
        const val tag: String = "pnr-sms-send-and-wait"
    }

    override fun handleMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
        context: Context,
    ) {
        PnrSmsCollector.startSendAndWait(context, call, result)
    }
}

class PnrSmsScanInboxHandler : MethodCallHandlerImpl() {
    companion object {
        const val tag: String = "pnr-sms-scan-inbox"
    }

    override fun handleMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
        context: Context,
    ) {
        val lookbackMs = (call.argument<Number>("lookbackMs")?.toLong() ?: (10 * 60_000L))
            .coerceIn(60_000L, 24 * 60 * 60_000L)
        result.success(PnrSmsCollector.scanInboxRecent(context, lookbackMs))
    }
}

class PnrSmsCancelHandler : MethodCallHandlerImpl() {
    companion object {
        const val tag: String = "pnr-sms-cancel"
    }

    override fun handleMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
        context: Context,
    ) {
        PnrSmsCollector.cancelActive()
        result.success(null)
    }
}
