package dev.apksim.composeapp

import android.app.Activity
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import android.os.SystemClock
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView

/**
 * apksim://alarms: how often each alarm set in onCreate has fired. "elapsed" is on the elapsedRealtime clock, the others
 * on the wall clock (RTC): "soon" in a second, "context" the same from another context's AlarmManager, "repeat" hourly
 * since three and a half hours ago (the times missed are one alarm), "hour" in an hour, "cancelled" cancelled at once.
 */
class AlarmsActivity : Activity() {
  private val fired = linkedMapOf("elapsed" to 0, "soon" to 0, "context" to 0, "repeat" to 0, "hour" to 0, "cancelled" to 0)
  private val lines = fired.keys.associateWith { lazy { TextView(this).apply { textSize = 18f; gravity = Gravity.CENTER } } }
  private val receiver = object : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
      val name = intent.getStringExtra("name")!!
      fired[name] = fired.getValue(name) + 1
      show()
    }
  }

  private fun operation(name: String) = PendingIntent.getBroadcast(this, name.hashCode(),
    Intent("dev.apksim.composeapp.ALARM").setPackage(packageName).putExtra("name", name), PendingIntent.FLAG_IMMUTABLE)

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    setContentView(LinearLayout(this).apply {
      orientation = LinearLayout.VERTICAL
      gravity = Gravity.CENTER
      lines.values.forEach { addView(it.value) }
    })
    show()
    registerReceiver(receiver, IntentFilter("dev.apksim.composeapp.ALARM"), Context.RECEIVER_NOT_EXPORTED)
    val alarms = getSystemService(AlarmManager::class.java)
    val now = System.currentTimeMillis()
    alarms.set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + 1000, operation("elapsed"))
    alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, now + 1000, operation("soon"))
    createConfigurationContext(resources.configuration).getSystemService(AlarmManager::class.java)
      .set(AlarmManager.RTC, now + 1000, operation("context"))
    alarms.setRepeating(AlarmManager.RTC, now - 7 * AlarmManager.INTERVAL_HALF_HOUR, AlarmManager.INTERVAL_HOUR, operation("repeat"))
    alarms.set(AlarmManager.RTC, now + AlarmManager.INTERVAL_HOUR, operation("hour"))
    alarms.set(AlarmManager.RTC, now + 1000, operation("cancelled"))
    alarms.cancel(operation("cancelled"))
  }

  override fun onDestroy() {
    val alarms = getSystemService(AlarmManager::class.java)
    fired.keys.forEach { alarms.cancel(operation(it)) }
    unregisterReceiver(receiver)
    super.onDestroy()
  }

  private fun show() = lines.forEach { (name, line) -> line.value.text = "$name: ${fired[name]}" }
}
