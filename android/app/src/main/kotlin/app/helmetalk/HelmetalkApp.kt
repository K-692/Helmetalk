package app.helmetalk

import android.app.Application

class HelmetalkApp : Application() {
    lateinit var ride: Ride; private set

    override fun onCreate() {
        super.onCreate()
        ride = Ride(this)
    }
}
