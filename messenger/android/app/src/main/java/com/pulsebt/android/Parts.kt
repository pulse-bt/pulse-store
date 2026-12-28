package com.pulsebt.android

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.util.Base64
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.rounded.Error
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.rounded.Bookmark
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File

object Pictures {
    private val cache = LruCache<String, ImageBitmap>(80)

    fun avatar(base64: String): ImageBitmap? {
        val key = "a${base64.length}:${base64.hashCode()}"
        cache.get(key)?.let { return it }
        return try {
            val raw = Base64.decode(base64, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(raw, 0, raw.size)?.asImageBitmap()?.also { cache.put(key, it) }
        } catch (_: Exception) {
            null
        }
    }

    fun cached(file: File): ImageBitmap? = cache.get(file.name)

    fun file(file: File): ImageBitmap? {
        cached(file)?.let { return it }
        return BitmapFactory.decodeFile(file.path)?.asImageBitmap()?.also { cache.put(file.name, it) }
    }

    /** Reads a picked photo upright, no side longer than [side]. */
    private fun load(context: Context, uri: Uri, side: Int): Bitmap? = try {
        if (Build.VERSION.SDK_INT >= 28) {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val scale = side.toFloat() / maxOf(info.size.width, info.size.height)
                if (scale < 1) decoder.setTargetSize(maxOf(1, (info.size.width * scale).toInt()), maxOf(1, (info.size.height * scale).toInt()))
            }
        } else {
            val raw = context.contentResolver.openInputStream(uri)!!.use { it.readBytes() }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(raw, 0, raw.size, bounds)
            val options = BitmapFactory.Options()
            while (maxOf(bounds.outWidth, bounds.outHeight) / (options.inSampleSize.coerceAtLeast(1) * 2) >= side) {
                options.inSampleSize = options.inSampleSize.coerceAtLeast(1) * 2
            }
            val picture = BitmapFactory.decodeByteArray(raw, 0, raw.size, options)
            val turn = when (ExifInterface(raw.inputStream()).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
            val factor = minOf(1f, side.toFloat() / maxOf(picture.width, picture.height))
            Bitmap.createBitmap(picture, 0, 0, picture.width, picture.height, Matrix().apply { postScale(factor, factor); postRotate(turn) }, true)
        }
    } catch (_: Exception) {
        null
    }

    private fun jpeg(picture: Bitmap, quality: Int) =
        ByteArrayOutputStream().also { picture.compress(Bitmap.CompressFormat.JPEG, quality, it) }.toByteArray()

    suspend fun forMessage(context: Context, uri: Uri): ByteArray? = withContext(Dispatchers.IO) {
        load(context, uri, 1600)?.let { jpeg(it, 80) }
    }

    suspend fun forAvatar(context: Context, uri: Uri): String? = withContext(Dispatchers.IO) {
        load(context, uri, 1024)?.let { full ->
            val side = minOf(full.width, full.height)
            val square = Bitmap.createBitmap(full, (full.width - side) / 2, (full.height - side) / 2, side, side)
            Base64.encodeToString(jpeg(Bitmap.createScaledBitmap(square, 256, 256, true), 75), Base64.NO_WRAP)
        }
    }
}

@Composable
fun rememberPhoto(file: File): ImageBitmap? {
    val picture by produceState(Pictures.cached(file), file) {
        if (value == null) value = withContext(Dispatchers.IO) { Pictures.file(file) }
    }
    return picture
}

/** The face of a chat: a person, or the bookmark of the saved notes */
@Composable
fun ChatAvatar(store: ChatStore, user: String, size: Dp = 52.dp, online: Boolean = false) {
    if (user == ChatStore.SAVED) {
        Box(Modifier.size(size).background(BrandFill, CircleShape), contentAlignment = Alignment.Center) {
            Icon(Icons.Rounded.Bookmark, null, Modifier.size(size * 0.46f), tint = Color.White)
        }
    } else Avatar(store.name(user), store.tone(user), store.people[user]?.photo, size, online)
}

@Composable
fun Avatar(name: String, tone: Tone, photo: String?, size: Dp = 52.dp, online: Boolean = false) {
    Box(Modifier.size(size)) {
        val picture = photo?.let { Pictures.avatar(it) }
        if (picture != null) {
            Image(picture, null, Modifier.fillMaxSize().clip(CircleShape), contentScale = ContentScale.Crop)
        } else {
            val letters = name.trim(' ', '@').split(' ').filter { it.isNotEmpty() }.take(2)
                .joinToString("") { String(Character.toChars(it.codePointAt(0))) }.uppercase().ifEmpty { "P" }
            Box(Modifier.fillMaxSize().background(tone.fill.copy(alpha = 0.88f), CircleShape), contentAlignment = Alignment.Center) {
                Text(letters, color = Color.White, fontSize = (size.value * 0.36f).sp, fontWeight = FontWeight.SemiBold)
            }
        }
        if (online) {
            Box(
                Modifier.align(Alignment.BottomEnd).size(size * 0.26f)
                    .background(LocalSoft.current.paper, CircleShape).padding(2.dp).background(OnlineGreen, CircleShape)
            )
        }
    }
}

@Composable
fun GlassIcon(icon: ImageVector, label: String, tint: Color? = null, onClick: () -> Unit) {
    Box(Modifier.size(46.dp).glass(CircleShape, tint).clickable(onClickLabel = label, onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, Modifier.size(21.dp), tint = tint ?: LocalSoft.current.ink)
    }
}

@Composable
fun FilledIcon(icon: ImageVector, label: String, tone: Tone, modifier: Modifier = Modifier) {
    Box(modifier.size(46.dp).background(tone.fill, CircleShape), contentAlignment = Alignment.Center) {
        Icon(icon, label, Modifier.size(21.dp), tint = Color.White)
    }
}

@Composable
fun StatusMark(status: Status, color: Color) {
    val soft = LocalSoft.current
    val (icon, label) = when (status) {
        Status.FAILED -> Icons.Rounded.Error to "Не доставлено"
        Status.SENDING -> Icons.Outlined.Schedule to "Отправляется"
        Status.SENT -> Icons.Rounded.Check to "Отправлено"
        Status.DELIVERED -> Icons.Outlined.CheckCircle to "Доставлено"
        Status.READ -> Icons.Rounded.CheckCircle to "Прочитано"
    }
    Icon(icon, label, Modifier.size(14.dp), tint = if (status == Status.FAILED) soft.danger else color)
}

@Composable
fun SoftField(
    value: String, onChange: (String) -> Unit, hint: String, modifier: Modifier = Modifier, maxLines: Int = 1,
    keyboard: KeyboardOptions = KeyboardOptions.Default, visual: VisualTransformation = VisualTransformation.None
) {
    val soft = LocalSoft.current
    BasicTextField(
        value, onChange, modifier.fillMaxWidth(), singleLine = maxLines == 1, maxLines = maxLines, keyboardOptions = keyboard,
        visualTransformation = visual, cursorBrush = SolidColor(soft.brand),
        textStyle = LocalTextStyle.current.copy(color = soft.ink, fontSize = 17.sp)
    ) { field ->
        Box(Modifier.background(soft.card, RoundedCornerShape(18.dp)).padding(horizontal = 18.dp, vertical = 16.dp)) {
            if (value.isEmpty()) Text(hint, color = soft.quiet, fontSize = 17.sp, maxLines = 1)
            field()
        }
    }
}

@Composable
fun BigButton(text: String, enabled: Boolean = true, onClick: () -> Unit) {
    Box(
        Modifier.fillMaxWidth().heightIn(min = 54.dp).clip(RoundedCornerShape(18.dp))
            .background(BrandFill.copy(alpha = if (enabled) 1f else 0.45f)).clickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center
    ) { Text(text, color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) }
}

@Composable
fun CardGroup(content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(LocalSoft.current.card).padding(vertical = 6.dp)) { content() }
}

@Composable
fun CardRow(title: String, icon: ImageVector, color: Color = LocalSoft.current.ink, onClick: (() -> Unit)? = null, end: @Composable RowScope.() -> Unit = {}) {
    Row(
        Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
            .heightIn(min = 52.dp).padding(horizontal = 18.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Icon(icon, null, Modifier.size(22.dp), tint = color)
        Text(title, Modifier.weight(1f), color = color, fontSize = 16.sp)
        end()
    }
}

@Composable
fun ColorDot(hex: String, selected: Boolean, label: String, onClick: () -> Unit) {
    val color = Tone.color(hex)
    Box(
        Modifier.size(48.dp).clip(CircleShape).clickable(onClickLabel = label, onClick = onClick)
            .then(if (selected) Modifier.border(2.dp, color, CircleShape) else Modifier).padding(5.dp).background(color, CircleShape),
        contentAlignment = Alignment.Center
    ) { if (selected) Icon(Icons.Rounded.Check, "Выбран", tint = Color.White) }
}
