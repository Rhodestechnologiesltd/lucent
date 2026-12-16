package app.lucent.android

import android.app.Application
import app.lucent.android.log.AppLog
import app.lucent.android.pro.BillingManager

class LucentApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        AppLog.start(this)
        BillingManager.start(this)
    }
}
