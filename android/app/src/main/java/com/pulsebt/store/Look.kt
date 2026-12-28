package com.pulsebt.store

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** The look of the iPhone store */
class Soft(val dark: Boolean, accent: Long) {
    val fill = Color(0xFF000000 or accent)
    val brand = if (dark) lerp(fill, Color.White, 0.5f) else fill
    val paper = if (dark) Color(0xFF201E22) else Color(0xFFFBFAF8)
    val card = if (dark) Color(0xFF2C2A2F) else Color(0xFFF0EEEA)
    val ink = if (dark) Color(0xFFECE8E3) else Color(0xFF242226)
    val quiet = if (dark) Color(0xFFA6A1AA) else Color(0xFF6D6972)
    val danger = if (dark) Color(0xFFF08A80) else Color(0xFFB3382F)
    val caution = if (dark) Color(0xFFE0B860) else Color(0xFF85600F)

    companion object {
        val accents = listOf(0x5A66B0L to "Синий", 0xB0426AL to "Малиновый", 0x3F7D5EL to "Зелёный", 0x7A58B5L to "Фиолетовый", 0xA85B2CL to "Рыжий", 0x2F739AL to "Голубой")
    }
}

val LocalSoft = compositionLocalOf { Soft(false, 0x5A66B0) }

@Composable
fun StoreTheme(theme: String, accent: Long, content: @Composable () -> Unit) {
    val dark = theme == "dark" || theme != "light" && isSystemInDarkTheme()
    val soft = Soft(dark, accent)
    val scheme = (if (dark) darkColorScheme() else lightColorScheme()).copy(
        primary = soft.fill, onPrimary = Color.White, background = soft.paper, onBackground = soft.ink, surface = soft.paper, onSurface = soft.ink,
        surfaceVariant = soft.card, onSurfaceVariant = soft.quiet, outline = soft.quiet, surfaceContainer = soft.card, surfaceContainerLow = soft.paper,
        surfaceContainerHigh = soft.card, surfaceContainerHighest = soft.card, surfaceTint = soft.card, error = soft.danger
    )
    MaterialTheme(colorScheme = scheme) { CompositionLocalProvider(LocalSoft provides soft, LocalContentColor provides soft.ink, content = content) }
}

@Composable
fun Modifier.floating(shape: Shape): Modifier {
    val soft = LocalSoft.current
    return shadow(10.dp, shape, ambientColor = Color.Black.copy(alpha = 0.25f), spotColor = Color.Black.copy(alpha = 0.25f))
        .background(soft.paper.copy(alpha = 0.97f), shape).border(0.5.dp, soft.ink.copy(alpha = 0.08f), shape).clip(shape)
}

@Composable
fun BigButton(text: String, enabled: Boolean = true, soft: Boolean = false, danger: Boolean = false, part: Float? = null, onClick: () -> Unit) {
    val look = LocalSoft.current
    val fill = if (soft) look.card else if (danger) Color(0xFFB3382F) else look.fill
    Box(
        Modifier.fillMaxWidth().heightIn(min = 54.dp).clip(RoundedCornerShape(18.dp)).background(fill.copy(alpha = if (enabled || part != null) 1f else 0.45f))
            .drawBehind { if (part != null) drawRect(Color.White.copy(alpha = 0.22f), size = Size(size.width * part, size.height)) }
            .clickable(enabled = enabled && part == null, onClick = onClick).padding(horizontal = 14.dp),
        contentAlignment = Alignment.Center
    ) { Text(text, color = if (soft) look.brand else Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center) }
}

@Composable
fun Panel(title: String? = null, content: @Composable ColumnScope.() -> Unit) = Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
    if (title != null) Heading(title)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(LocalSoft.current.card).padding(vertical = 6.dp), content = content)
}

@Composable
fun Heading(text: String) = Text(text, Modifier.padding(start = 6.dp).semantics { heading() }, color = LocalSoft.current.quiet, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)

@Composable
fun Line(title: String, icon: ImageVector, note: String? = null, color: Color = LocalSoft.current.ink, enabled: Boolean = true, onClick: (() -> Unit)? = null, end: @Composable RowScope.() -> Unit = {}) = Row(
    Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(enabled = enabled, onClick = onClick) else Modifier).heightIn(min = 52.dp).padding(horizontal = 18.dp, vertical = 7.dp),
    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
) {
    Icon(icon, null, Modifier.size(22.dp), tint = color)
    Column(Modifier.weight(1f)) {
        Text(title, color = color, fontSize = 16.sp)
        if (note != null) Text(note, color = LocalSoft.current.quiet, fontSize = 13.sp, lineHeight = 17.sp)
    }
    end()
}

@Composable
fun Next(value: String = "") = Row(verticalAlignment = Alignment.CenterVertically) {
    val quiet = LocalSoft.current.quiet
    Text(value, color = quiet, fontSize = 15.sp)
    Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, Modifier.size(22.dp), tint = quiet)
}

@Composable
fun SwitchLine(title: String, icon: ImageVector, note: String, on: Boolean, enabled: Boolean = true, onChange: (Boolean) -> Unit) =
    Line(title, icon, note, enabled = enabled, onClick = { onChange(!on) }) { Switch(on, onChange, enabled = enabled) }

@Composable
fun Field(value: String, hint: String, onChange: (String) -> Unit) {
    val soft = LocalSoft.current
    BasicTextField(
        value, onChange, Modifier.fillMaxWidth(), singleLine = true, cursorBrush = SolidColor(soft.brand),
        keyboardOptions = KeyboardOptions(KeyboardCapitalization.None, false, KeyboardType.Uri), textStyle = LocalTextStyle.current.copy(color = soft.ink, fontSize = 17.sp)
    ) { field ->
        Box(Modifier.background(soft.card, RoundedCornerShape(18.dp)).padding(horizontal = 18.dp, vertical = 16.dp)) {
            if (value.isEmpty()) Text(hint, color = soft.quiet, fontSize = 17.sp, maxLines = 1)
            field()
        }
    }
}

@Composable
fun Sheet(title: String, note: String? = null, onClose: () -> Unit, content: @Composable ColumnScope.() -> Unit) =
    ModalBottomSheet(onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = LocalSoft.current.paper) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).imePadding().padding(horizontal = 20.dp).padding(bottom = 36.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(title, Modifier.semantics { heading() }, fontSize = 23.sp, fontWeight = FontWeight.Bold)
            if (note != null) Text(note, color = LocalSoft.current.quiet, fontSize = 15.sp, lineHeight = 20.sp)
            content()
        }
    }
