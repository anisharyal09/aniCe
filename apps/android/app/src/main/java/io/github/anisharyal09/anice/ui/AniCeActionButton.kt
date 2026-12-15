// SPDX-License-Identifier: GPL-3.0-or-later
// Shares Home's compact action face while preserving Material's native interaction area.
package io.github.anisharyal09.anice.ui

import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.material3.ButtonColors
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.dp

@Composable
fun aniCeProminentButtonColors(): ButtonColors {
    val colors = MaterialTheme.colorScheme
    val isDark = colors.surface.luminance() < 0.5f
    return ButtonDefaults.filledTonalButtonColors(
        containerColor = if (isDark) colors.primary.copy(alpha = 0.08f).compositeOver(colors.secondaryContainer)
        else colors.secondaryContainer,
        contentColor = if (isDark) colors.onSecondaryContainer.copy(alpha = 0.88f) else colors.onSecondaryContainer,
        disabledContainerColor = colors.surfaceVariant.copy(alpha = 0.5f),
        disabledContentColor = colors.onSurface.copy(alpha = 0.38f),
    )
}

@Composable
internal fun AniCeActionButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    prominent: Boolean = false,
    content: @Composable RowScope.() -> Unit,
) {
    // Material reserves a 48 dp target around the smaller 32 dp face.
    val buttonModifier = modifier.defaultMinSize(minHeight = 32.dp)
    val padding = PaddingValues(horizontal = 10.dp, vertical = 2.dp)
    val colors = MaterialTheme.colorScheme
    val isDark = colors.surface.luminance() < 0.5f
    if (prominent) {
        FilledTonalButton(
            onClick = onClick,
            modifier = buttonModifier,
            enabled = enabled,
            shape = MaterialTheme.shapes.small,
            contentPadding = padding,
            colors = aniCeProminentButtonColors(),
            content = content,
        )
    } else {
        OutlinedButton(
            onClick = onClick,
            modifier = buttonModifier,
            enabled = enabled,
            shape = MaterialTheme.shapes.small,
            contentPadding = padding,
            colors = ButtonDefaults.outlinedButtonColors(
                containerColor = colors.surfaceVariant,
                contentColor = if (isDark) colors.onSurface.copy(alpha = 0.88f) else colors.onSurface,
            ),
            content = content,
        )
    }
}
