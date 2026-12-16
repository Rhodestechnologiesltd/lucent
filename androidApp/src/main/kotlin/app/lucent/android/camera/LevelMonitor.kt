package app.lucent.android.camera

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import kotlin.math.atan2

/** The phone's tilt for the level guide: degrees from level, held upright (portrait). */
class LevelMonitor(context: Context, private val onRoll: (Double) -> Unit) : SensorEventListener {
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val gravity: Sensor? = sensors.getDefaultSensor(Sensor.TYPE_GRAVITY)
    private var smoothed = 0.0

    val isAvailable: Boolean get() = gravity != null

    fun start() { gravity?.let { sensors.registerListener(this, it, SensorManager.SENSOR_DELAY_UI) } }
    fun stop() = sensors.unregisterListener(this)

    override fun onSensorChanged(event: SensorEvent) {
        val (x, y) = event.values[0].toDouble() to event.values[1].toDouble()
        val roll = Math.toDegrees(atan2(x, y))
        smoothed += (roll - smoothed) * 0.25
        onRoll(smoothed)
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
}
