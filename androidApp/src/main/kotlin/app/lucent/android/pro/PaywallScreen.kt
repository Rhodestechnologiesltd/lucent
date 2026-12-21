package app.lucent.android.pro

import android.app.Activity
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.HdrOn
import androidx.compose.material.icons.filled.Monitor
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material.icons.filled.RawOn
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.WaterDrop
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.lucent.android.camera.PaywallReason
import app.lucent.android.logic.Plan
import app.lucent.android.ui.Palette

/**
 * Lucent Pro: shown once at first launch (before the camera starts) and whenever a free user taps
 * a Pro feature. Google Play's own sheet takes the payment. The ✕ always leads to the free version.
 */
@Composable
fun PaywallScreen(reason: PaywallReason, onClose: () -> Unit) {
    val context = LocalContext.current
    val state by BillingManager.state.collectAsStateWithLifecycle()
    var selected by remember { mutableStateOf(Plan.YEARLY) }
    var working by remember { mutableStateOf(false) }

    DisposableEffect(Unit) {
        BillingManager.onPurchaseFinished = { ok ->
            working = false
            if (ok) onClose()
        }
        onDispose { BillingManager.onPurchaseFinished = {} }
    }
    BackHandler(enabled = !working) { onClose() }

    Box(Modifier.fillMaxSize().background(Palette.surround)) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).statusBarsPadding().navigationBarsPadding()
                .padding(horizontal = 20.dp).padding(top = 56.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            LucentSymbol(Modifier.size(52.dp))
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(headline(reason), fontSize = 32.sp, fontWeight = FontWeight.Bold, color = Palette.ink)
                Text(
                    if (state.isPro) "Lensora Pro is active on this Google account. Thank you."
                    else state.advertisedTrialDays?.let { "Every tool for serious photos and video. Try it free for $it days." }
                        ?: "Every tool for serious photos and video.",
                    color = Palette.quiet, fontSize = 16.sp,
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Benefit(Icons.Filled.WaterDrop, "No watermark", "Photos and videos save clean.")
                Benefit(Icons.Filled.Tune, "Manual controls", "ISO, shutter, focus and white balance, where your phone allows them.")
                Benefit(Icons.Filled.RawOn, "RAW photos (DNG)", "Every bit of detail the sensor records, when your phone offers RAW.")
                Benefit(Icons.Filled.HdrOn, "HDR video", "10-bit HLG on phones that support it.")
                Benefit(Icons.Filled.Monitor, "Histogram, focus peaking, false colour", "Judge exposure and focus like a cinema camera.")
            }
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Palette.deck).padding(12.dp)) {
                Text("Free version", color = Palette.ink, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    "The full camera with scenes, suggestions, looks and the editor. JPEG photos and SDR video, with a “Shot on Lensora” mark across the middle.",
                    color = Palette.quiet, fontSize = 13.sp,
                )
            }

            if (state.offers.isEmpty()) {
                Row(Modifier.fillMaxWidth().heightIn(min = 60.dp), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                    if (state.loading) { CircularProgressIndicator(color = Palette.ink, modifier = Modifier.size(20.dp)); Spacer(Modifier.width(10.dp)) }
                    Text(state.error ?: "Loading plans…", color = Palette.quiet, fontSize = 13.sp)
                }
                if (state.error != null) {
                    Text("Try again", color = Palette.ink, modifier = Modifier.align(Alignment.CenterHorizontally).clickable { BillingManager.retry() }.padding(8.dp))
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Plan.entries.forEach { plan -> PlanCard(plan, state, plan == selected) { selected = plan } }
                }
            }

            val owned = (selected == Plan.LIFETIME && state.lifetime) || (selected != Plan.LIFETIME && state.subscribed)
            val title = when {
                owned -> "You have this"
                selected == Plan.LIFETIME -> "Buy Lifetime"
                state.offers[selected]?.trialDays != null -> "Start ${state.offers[selected]?.trialDays}-Day Free Trial"
                else -> "Subscribe"
            }
            val enabled = !working && state.offers[selected] != null && !owned
            Box(
                Modifier.fillMaxWidth().heightIn(min = 54.dp).clip(RoundedCornerShape(14.dp))
                    .background(if (enabled) Palette.plate else Palette.plate.copy(alpha = 0.4f))
                    .clickable(enabled = enabled, role = Role.Button) {
                        val activity = context as? Activity ?: return@clickable
                        working = BillingManager.purchase(activity, selected)
                    },
                contentAlignment = Alignment.Center,
            ) {
                if (working) CircularProgressIndicator(color = Palette.onPlate, modifier = Modifier.size(22.dp))
                else Text(title, color = Palette.onPlate, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            }
            state.note?.let { Text(it, color = Palette.warning, fontSize = 13.sp, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth()) }
            Text(state.disclosure(selected), color = Palette.quiet, fontSize = 12.sp)

            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                    Link("Restore Purchases") {
                        working = true
                        BillingManager.refresh { pro -> working = false; if (pro) onClose() }
                    }
                    if (state.subscribed) Link("Manage Subscription") {
                        context.startActivity(Intent(Intent.ACTION_VIEW, BillingManager.manageUri(context.packageName)))
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                    Link("Google Play Terms") { context.startActivity(Intent(Intent.ACTION_VIEW, LucentLinks.terms)) }
                    Link("Privacy Policy") { context.startActivity(Intent(Intent.ACTION_VIEW, LucentLinks.privacy)) }
                }
            }
        }

        Box(
            Modifier.statusBarsPadding().padding(start = 12.dp, top = 4.dp).size(48.dp)
                .clickable(enabled = !working, role = Role.Button) { onClose() }
                .semantics { contentDescription = if (reason == PaywallReason.ONBOARDING) "Continue with the free version" else "Close" },
            contentAlignment = Alignment.Center,
        ) {
            Box(Modifier.size(38.dp).clip(CircleShape).background(Palette.deck), contentAlignment = Alignment.Center) {
                Icon(Icons.Filled.Close, contentDescription = null, tint = Palette.ink, modifier = Modifier.size(18.dp))
            }
        }
    }
}

private fun headline(reason: PaywallReason) = when (reason) {
    PaywallReason.ONBOARDING, PaywallReason.SETTINGS -> "Lensora Pro"
    PaywallReason.MANUAL_CONTROLS -> "Manual controls are Pro"
    PaywallReason.RAW -> "RAW is Pro"
    PaywallReason.HDR_VIDEO -> "HDR video is Pro"
    PaywallReason.WATERMARK -> "Remove the watermark"
}

@Composable
private fun Benefit(icon: ImageVector, title: String, detail: String) {
    Row(verticalAlignment = Alignment.Top) {
        Icon(icon, contentDescription = null, tint = Palette.ink, modifier = Modifier.size(22.dp))
        Spacer(Modifier.width(12.dp))
        Column {
            Text(title, color = Palette.ink, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(detail, color = Palette.quiet, fontSize = 13.sp)
        }
    }
}

@Composable
private fun PlanCard(plan: Plan, state: BillingManager.State, isSelected: Boolean, onClick: () -> Unit) {
    val offer = state.offers[plan]
    val fg = if (isSelected) Palette.onPlate else Palette.ink
    val sub = if (isSelected) Palette.onPlate.copy(alpha = 0.75f) else Palette.quiet
    val subtitle = when (plan) {
        Plan.YEARLY -> listOfNotNull(offer?.trialDays?.let { "$it-day free trial" } ?: "Billed yearly", BillingManager.yearlyPerMonth()).joinToString(" · ")
        Plan.MONTHLY -> offer?.trialDays?.let { "$it-day free trial" } ?: "Billed monthly"
        Plan.LIFETIME -> "One payment, no subscription"
    }
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(if (isSelected) Palette.plate else Palette.deck)
            .then(if (isSelected) Modifier else Modifier.border(1.dp, Palette.separator, RoundedCornerShape(14.dp)))
            .clickable(enabled = offer != null, role = Role.RadioButton, onClick = onClick).padding(14.dp)
            .semantics { selected = isSelected; contentDescription = "${plan.title}, ${offer?.price ?: ""}, $subtitle" },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(if (isSelected) Icons.Filled.CheckCircle else Icons.Filled.RadioButtonUnchecked, null, tint = if (isSelected) Palette.onPlate else Palette.quiet)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(plan.title, color = fg, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                if (plan == Plan.YEARLY) {
                    Spacer(Modifier.width(6.dp))
                    Text("BEST VALUE", color = fg, fontSize = 10.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.clip(RoundedCornerShape(50)).background(if (isSelected) Palette.onPlate.copy(alpha = 0.12f) else Palette.separator)
                            .padding(horizontal = 6.dp, vertical = 2.dp))
                }
            }
            Text(subtitle, color = sub, fontSize = 13.sp)
        }
        Column(horizontalAlignment = Alignment.End) {
            Text(offer?.price ?: "—", color = fg, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            Text(when (plan) { Plan.LIFETIME -> "once"; Plan.MONTHLY -> "per month"; Plan.YEARLY -> "per year" }, color = sub, fontSize = 12.sp)
        }
    }
}

@Composable
private fun Link(text: String, onClick: () -> Unit) {
    Text(text, color = Palette.ink, fontSize = 13.sp, modifier = Modifier.clickable(onClick = onClick).padding(vertical = 8.dp))
}

/** The Lucent symbol (the L of light) in the brand gradient. */
@Composable
fun LucentSymbol(modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val s = minOf(size.width, size.height) / 100f
        val path = Path().apply {
            moveTo(22 * s, 26 * s); lineTo(40 * s, 15 * s); lineTo(40 * s, 70 * s)
            lineTo(78 * s, 70 * s); lineTo(78 * s, 85 * s); lineTo(22 * s, 85 * s); close()
        }
        drawPath(path, Brush.linearGradient(
            listOf(Color(0xFF7CF0E0), Color(0xFF4FD3EA), Color(0xFF3B82F6), Color(0xFF8B5CF6)),
            start = Offset(10 * s, 15 * s), end = Offset(90 * s, 85 * s),
        ))
        drawCircle(Color(0xFF4FD3EA).copy(alpha = 0.22f), radius = 13 * s, center = Offset(67 * s, 37 * s))
        drawCircle(Color(0xFFF1F1EC), radius = 7.5f * s, center = Offset(67 * s, 37 * s))
    }
}
