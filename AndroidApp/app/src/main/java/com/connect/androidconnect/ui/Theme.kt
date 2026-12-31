package com.connect.androidconnect.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

private val Light = lightColorScheme(
    primary = Color(0xFF1F5EFF), onPrimary = Color.White,
    primaryContainer = Color(0xFFE0E9FF), onPrimaryContainer = Color(0xFF0A2A80),
    secondaryContainer = Color(0xFFE0E9FF), onSecondaryContainer = Color(0xFF0A2A80),
    background = Color(0xFFF3F5F9), onBackground = Color(0xFF10141C),
    surface = Color.White, onSurface = Color(0xFF10141C),
    surfaceVariant = Color(0xFFE8ECF3), onSurfaceVariant = Color(0xFF555E6D),
    outlineVariant = Color(0xFFE3E7EE), error = Color(0xFFC62F2F),
)
private val Dark = darkColorScheme(
    primary = Color(0xFF7FA4FF), onPrimary = Color(0xFF04194F),
    primaryContainer = Color(0xFF1B2F63), onPrimaryContainer = Color(0xFFDCE6FF),
    secondaryContainer = Color(0xFF1B2F63), onSecondaryContainer = Color(0xFFDCE6FF),
    background = Color(0xFF0D1015), onBackground = Color(0xFFE9ECF2),
    surface = Color(0xFF171B22), onSurface = Color(0xFFE9ECF2),
    surfaceVariant = Color(0xFF252B35), onSurfaceVariant = Color(0xFFA2ACBC),
    outlineVariant = Color(0xFF282E38), error = Color(0xFFFF8A80),
)

@Composable
fun ConnectTheme(content: @Composable () -> Unit) = MaterialTheme(
    colorScheme = if (isSystemInDarkTheme()) Dark else Light,
    shapes = Shapes(medium = RoundedCornerShape(16.dp), large = RoundedCornerShape(24.dp)),
    content = content,
)
