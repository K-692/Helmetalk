package app.helmetalk

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import app.helmetalk.ui.HelmetalkScreen

class MainActivity : ComponentActivity() {
    private val ride get() = (application as HelmetalkApp).ride
    private var startAfterPermission = false

    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (startAfterPermission) { startAfterPermission = false; ride.start(openLobby = true) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContent { HelmetalkScreen(ride, onStart = ::startRide) }
        // Was riding when the app closed: carry on (open the lobby only if there's no group yet).
        if (ride.prefs.rideActive && ride.hasMic() && !ride.session.active) ride.start(openLobby = ride.session.crew.isEmpty())
    }

    override fun onResume() {
        super.onResume()
        ride.refresh()
    }

    private fun startRide() {
        val wanted = buildList {
            add(Manifest.permission.RECORD_AUDIO)
            if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
            if (Build.VERSION.SDK_INT >= 31) add(Manifest.permission.BLUETOOTH_CONNECT)
        }.filter { ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED }
        if (wanted.isEmpty()) ride.start(openLobby = true)
        else { startAfterPermission = true; permissions.launch(wanted.toTypedArray()) }
    }
}
