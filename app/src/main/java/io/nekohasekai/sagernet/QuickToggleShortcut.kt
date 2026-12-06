/*******************************************************************************
 *                                                                             *
 *  Copyright (C) 2017 by Max Lv <max.c.lv@gmail.com>                          *
 *  Copyright (C) 2017 by Mygod Studio <contact-shadowsocks-android@mygod.be>  *
 *                                                                             *
 *  This program is free software: you can redistribute it and/or modify       *
 *  it under the terms of the GNU General Public License as published by       *
 *  the Free Software Foundation, either version 3 of the License, or          *
 *  (at your option) any later version.                                        *
 *                                                                             *
 *  This program is distributed in the hope that it will be useful,            *
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of             *
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the              *
 *  GNU General Public License for more details.                               *
 *                                                                             *
 *  You should have received a copy of the GNU General Public License          *
 *  along with this program. If not, see <http://www.gnu.org/licenses/>.       *
 *                                                                             *
 *******************************************************************************/

package io.nekohasekai.sagernet

import android.app.Activity
import android.content.Intent
import android.content.pm.ShortcutManager
import android.os.Build
import android.os.Bundle
import androidx.core.content.getSystemService
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import io.nekohasekai.sagernet.bg.BaseService
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.runOnIoDispatcher
import io.nekohasekai.sagernet.ktx.runOnMainDispatcher

@Suppress("DEPRECATION")
class QuickToggleShortcut : Activity() {
    private var profileId = -1L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent.action == Intent.ACTION_CREATE_SHORTCUT) {
            setResult(RESULT_OK, ShortcutManagerCompat.createShortcutResultIntent(this,
                ShortcutInfoCompat.Builder(this, "toggle")
                    .setIntent(Intent(this,
                        QuickToggleShortcut::class.java).setAction(Intent.ACTION_MAIN))
                    .setIcon(IconCompat.createWithResource(this,
                        R.drawable.ic_qu_shadowsocks_launcher))
                    .setShortLabel(getString(R.string.quick_toggle))
                    .build()))
            finish()
        } else {
            // Exported shortcut: only the launcher (pinned shortcut), our own widget or the
            // system UI may flip the tunnel. An arbitrary app that launches us must finish
            // without touching the service.
            if (!ShortcutCallerGuard.isTrustedCaller(this)) {
                finish()
                return
            }
            profileId = intent.getLongExtra("profile", -1L)
            // Same process as the service (P6): read the shared state directly, no AIDL bind.
            toggle()
            if (Build.VERSION.SDK_INT >= 25) {
                getSystemService<ShortcutManager>()!!.reportShortcutUsed(if (profileId >= 0) "shortcut-profile-$profileId" else "toggle")
            }
            finish()
        }
    }

    private fun toggle() {
        val state = DataStore.serviceState
        when {
            state.canStop -> {
                if (profileId == DataStore.selectedProxy || profileId == -1L) {
                    SagerNet.stopService()
                } else {
                    selectProfile { SagerNet.reloadService() }
                }
            }
            state == BaseService.State.Stopped || state == BaseService.State.Idle -> {
                if (profileId >= 0L) selectProfile { SagerNet.startServiceQuick() }
                else SagerNet.startServiceQuick()
            }
        }
    }

    /**
     * T7-07/KB-07: `selectedProxy` is a settings-document delegate — one assignment is a
     * whole read-modify-write plus an fsync — and [onCreate] runs on the main thread. Write the
     * selection off main, then run the service hop on main, as BaseService does.
     */
    private fun selectProfile(after: () -> Unit) {
        val id = profileId
        runOnIoDispatcher {
            if (DataStore.selectedProxy != id) DataStore.selectedProxy = id
            runOnMainDispatcher { after() }
        }
    }
}
