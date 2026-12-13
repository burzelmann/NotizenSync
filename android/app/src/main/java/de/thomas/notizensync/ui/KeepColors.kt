package de.thomas.notizensync.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Photo
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import de.thomas.notizensync.core.NoteColor
import de.thomas.notizensync.data.AttachmentStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
fun AttachmentBitmapImage(
    attachmentStore: AttachmentStore,
    sha256: String,
    contentDescription: String?,
    modifier: Modifier = Modifier,
    contentScale: ContentScale = ContentScale.Crop
) {
    val bitmap by produceState<ImageBitmap?>(initialValue = null, key1 = sha256) {
        value = withContext(Dispatchers.IO) {
            val file = attachmentStore.fileFor(sha256)
            if (file.exists()) {
                BitmapFactory.decodeFile(file.absolutePath)?.asImageBitmap()
            } else {
                null
            }
        }
    }
    val bmp = bitmap
    if (bmp != null) {
        Image(
            bitmap = bmp,
            contentDescription = contentDescription,
            contentScale = contentScale,
            modifier = modifier
        )
    } else {
        Box(
            modifier = modifier.background(MaterialTheme.colorScheme.surfaceVariant),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.Default.Photo,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

object KeepColors {
    fun label(color: NoteColor): String = when (color) {
        NoteColor.DEFAULT -> "Standard"
        NoteColor.CORAL -> "Koralle"
        NoteColor.PEACH -> "Pfirsich"
        NoteColor.SAND -> "Sand"
        NoteColor.SAGE -> "Salbei"
        NoteColor.MINT -> "Minze"
        NoteColor.FOG -> "Nebel"
        NoteColor.LAVENDER -> "Lavendel"
        NoteColor.BLOSSOM -> "Blüte"
    }

    @Composable
    fun cardBackground(color: NoteColor, darkTheme: Boolean = isSystemInDarkTheme()): Color =
        when (color) {
            NoteColor.DEFAULT -> if (darkTheme) Color(0xFF1A202C) else Color.White
            NoteColor.CORAL -> if (darkTheme) Color(0xFF6B1D2B) else Color(0xFFFAAFA8)
            NoteColor.PEACH -> if (darkTheme) Color(0xFF642C16) else Color(0xFFF39F76)
            NoteColor.SAND -> if (darkTheme) Color(0xFF6B480B) else Color(0xFFFFF8B8)
            NoteColor.SAGE -> if (darkTheme) Color(0xFF234937) else Color(0xFFE2F6D3)
            NoteColor.MINT -> if (darkTheme) Color(0xFF0E534F) else Color(0xFFB4DDD3)
            NoteColor.FOG -> if (darkTheme) Color(0xFF214E62) else Color(0xFFD4E4ED)
            NoteColor.LAVENDER -> if (darkTheme) Color(0xFF422C56) else Color(0xFFD3BFDB)
            NoteColor.BLOSSOM -> if (darkTheme) Color(0xFF623348) else Color(0xFFF6E2DD)
        }

    @Composable
    fun swatch(color: NoteColor, darkTheme: Boolean = isSystemInDarkTheme()): Color =
        if (color == NoteColor.DEFAULT) {
            if (darkTheme) Color(0xFF2D3748) else Color(0xFFF1F5F9)
        } else {
            cardBackground(color, darkTheme)
        }

    @Composable
    fun cardBorder(color: NoteColor, darkTheme: Boolean = isSystemInDarkTheme()): Color =
        if (color == NoteColor.DEFAULT) {
            if (darkTheme) Color(0x28FFFFFF) else Color(0x22000000)
        } else {
            if (darkTheme) Color(0x30FFFFFF) else Color(0x1A000000)
        }
}
