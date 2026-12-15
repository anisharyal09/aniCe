// SPDX-License-Identifier: GPL-3.0-or-later
// Presents mutually exclusive choices as one compact, theme-aware Material 3 segmented row.
package io.github.anisharyal09.anice.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.text.style.TextOverflow

@Composable
fun <T> AniCeSegmentedControl(
    options: List<Pair<T, String>>,
    selected: T,
    onSelected: (T) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val colors = MaterialTheme.colorScheme
    val activeContainer = colors.primary.copy(alpha = 0.22f).compositeOver(colors.secondaryContainer)
    val buttonColors = SegmentedButtonDefaults.colors(
        activeContainerColor = activeContainer,
        activeContentColor = colors.onSurface,
        activeBorderColor = colors.primary.copy(alpha = 0.65f),
        inactiveContainerColor = Color.Transparent,
        inactiveContentColor = colors.onSurfaceVariant,
        inactiveBorderColor = colors.outlineVariant,
    )
    SingleChoiceSegmentedButtonRow(modifier = modifier) {
        options.forEachIndexed { index, (value, title) ->
            val isSelected = value == selected
            SegmentedButton(
                selected = isSelected,
                onClick = { if (!isSelected) onSelected(value) },
                shape = SegmentedButtonDefaults.itemShape(
                    index = index,
                    count = options.size,
                    baseShape = MaterialTheme.shapes.small,
                ),
                enabled = enabled,
                colors = buttonColors,
            ) {
                Text(
                    title,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}
