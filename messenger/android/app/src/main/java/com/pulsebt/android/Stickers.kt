package com.pulsebt.android

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics

private val Ink = Color(0xFF242226)

/** Pulse's own stickers, drawn from paths. Only the number is sent, so the order must never change (iOS: Stickers.swift). */
class Sticker(val name: String, val color: Color, val lines: List<Pair<String, Color?>>, val ovals: List<Pair<Rect, Color?>> = emptyList()) {
    companion object {
        const val SHAPE = "M50 14c25 0 36 16 36 38S72 90 50 90 14 74 14 52s11-38 36-38z"
        private fun oval(x: Float, y: Float, rx: Float, ry: Float) = Rect(x - rx, y - ry, x + rx, y + ry)

        val all = listOf(
            Sticker("Привет", Color(0xFFE9A23B), listOf("M36 50q4-5 8 0M56 50q4-5 8 0M40 62q10 11 20 0" to null, "M84 34q9-8 6-18" to null)),
            Sticker(
                "Люблю", Color(0xFFD8627F), listOf(
                    "M40 56c-9-6-7-14-2-14 3 0 4 3 4 3s1-3 4-3c5 0 5 8-6 14zM62 56c-9-6-7-14-2-14 3 0 4 3 4 3s1-3 4-3c5 0 5 8-6 14z" to Color.White,
                    "M42 66q8 7 16 0" to null
                )
            ),
            Sticker("Смешно", Color(0xFF5FA777), listOf("M34 46l9 4-9 4M66 46l-9 4 9 4" to null, "M38 61h24q-2 14-12 14q-10 0-12-14z" to Color.White)),
            Sticker("Сплю", Color(0xFF7D86CC), listOf("M35 51q5 5 10 0M55 51q5 5 10 0" to null, "M76 20h10L76 32h10" to null), listOf(oval(50f, 65f, 4f, 4f) to null)),
            Sticker("Ого", Color(0xFFC98452), emptyList(), listOf(oval(40f, 49f, 4f, 4f) to Ink, oval(60f, 49f, 4f, 4f) to Ink, oval(50f, 66f, 6f, 8f) to null)),
            Sticker("Грущу", Color(0xFF6FA3BD), listOf("M35 47q5-4 10 0M55 47q5-4 10 0M41 69q9-9 18 0" to null, "M64 54q5 8 0 10-5-2 0-10z" to Color.White))
        )
    }
}

@Composable
fun StickerView(index: Int, modifier: Modifier) {
    val sticker = Sticker.all.getOrNull(index) ?: return
    val body = remember { PathParser().parsePathString(Sticker.SHAPE).toPath() }
    val parts = remember(index) {
        sticker.lines.map { (line, fill) -> PathParser().parsePathString(line).toPath() to fill } +
            sticker.ovals.map { (rect, fill) -> Path().apply { addOval(rect) } to fill }
    }
    Canvas(modifier.semantics { contentDescription = "Стикер «${sticker.name}»" }) {
        scale(size.minDimension / 100f, Offset.Zero) {
            drawPath(body, sticker.color)
            drawPath(body, Color.White, style = Stroke(5f))
            parts.forEach { (path, fill) ->
                if (fill != null) drawPath(path, fill)
                drawPath(path, Ink, style = Stroke(3.5f, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
        }
    }
}
