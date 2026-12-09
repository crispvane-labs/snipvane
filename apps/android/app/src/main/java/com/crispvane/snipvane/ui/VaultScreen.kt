package com.crispvane.snipvane.ui

import android.content.Intent
import android.provider.Settings
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.windowsizeclass.WindowWidthSizeClass
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.crispvane.snipvane.auth.AndroidAuthCoordinator
import com.crispvane.snipvane.core.ConflictEntry
import com.crispvane.snipvane.core.SnippetRecord
import com.crispvane.snipvane.core.TextExpanderBridge
import com.crispvane.snipvane.platform.HostProfile
import com.crispvane.snipvane.sync.DriveSyncWorker
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VaultScreen(
    bridge: TextExpanderBridge,
    hostProfile: HostProfile,
    widthSizeClass: WindowWidthSizeClass,
    eInkMode: Boolean,
    onToggleEInk: (Boolean) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var snippets by remember { mutableStateOf(bridge.listSnippets()) }
    var conflicts by remember { mutableStateOf(bridge.listConflicts()) }
    var paused by remember { mutableStateOf(bridge.isPaused()) }
    var triggerText by remember { mutableStateOf("") }
    var replacementText by remember { mutableStateOf("") }
    var clientIdInput by remember { mutableStateOf("") }
    var passphraseInput by remember { mutableStateOf("") }
    var statusMessage by remember { mutableStateOf("Local Vault active (${hostProfile.formFactor.ffiName})") }
    var showImeDisclosure by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }

    val borderStroke = if (eInkMode) BorderStroke(1.dp, MaterialTheme.colorScheme.outline) else null

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text("SnipVane Vault")
                        Text(
                            text = "${hostProfile.formFactor.ffiName} · ${bridge.backendKind}",
                            style = MaterialTheme.typography.labelSmall,
                        )
                    }
                },
                actions = {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.padding(end = 8.dp),
                    ) {
                        Text("E-Ink", style = MaterialTheme.typography.labelMedium)
                        Switch(checked = eInkMode, onCheckedChange = onToggleEInk)
                    }
                },
            )
        },
    ) { padding ->
        val isExpandedLayout = widthSizeClass != WindowWidthSizeClass.Compact
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .padding(16.dp),
        ) {
            Text(
                text = statusMessage,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.primary,
            )
            Spacer(modifier = Modifier.height(10.dp))

            if (isExpandedLayout) {
                Row(
                    modifier = Modifier.fillMaxSize(),
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    SnippetListPane(
                        snippets = snippets,
                        modifier = Modifier.weight(1f),
                        borderStroke = borderStroke,
                        onDelete = { id ->
                            bridge.deleteSnippet(id)
                            snippets = bridge.listSnippets()
                        },
                    )
                    EditorAndCompliancePane(
                        modifier = Modifier.weight(1f),
                        paused = paused,
                        onPausedChange = { next ->
                            paused = next
                            bridge.setPaused(next)
                        },
                        triggerText = triggerText,
                        onTriggerChange = { triggerText = it },
                        replacementText = replacementText,
                        onReplacementChange = { replacementText = it },
                        onSaveSnippet = {
                            if (triggerText.isNotBlank() && replacementText.isNotBlank()) {
                                bridge.upsertSnippet(
                                    SnippetRecord(
                                        trigger = triggerText.trim(),
                                        replacement = replacementText,
                                    ),
                                )
                                triggerText = ""
                                replacementText = ""
                                snippets = bridge.listSnippets()
                                statusMessage = "Snippet saved locally."
                            }
                        },
                        conflicts = conflicts,
                        onRestoreConflict = { idx ->
                            bridge.restoreConflict(idx)
                            snippets = bridge.listSnippets()
                            conflicts = bridge.listConflicts()
                        },
                        clientIdInput = clientIdInput,
                        onClientIdChange = { clientIdInput = it },
                        passphraseInput = passphraseInput,
                        onPassphraseChange = { passphraseInput = it },
                        hostProfile = hostProfile,
                        onOpenImeDisclosure = { showImeDisclosure = true },
                        onStartOAuth = {
                            if (clientIdInput.isBlank()) {
                                statusMessage = "Enter a Google OAuth Client ID first."
                            } else {
                                AndroidAuthCoordinator.launchSystemBrowserPkce(context, clientIdInput)
                                statusMessage = "Launched system browser OAuth PKCE (drive.appdata)."
                            }
                        },
                        onRequestDeleteAccount = { showDeleteConfirm = true },
                        syncAvailable = bridge.supportsDriveSync,
                        borderStroke = borderStroke,
                    )
                }
            } else {
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    item {
                        EditorAndCompliancePane(
                            modifier = Modifier.fillMaxWidth(),
                            paused = paused,
                            onPausedChange = { next ->
                                paused = next
                                bridge.setPaused(next)
                            },
                            triggerText = triggerText,
                            onTriggerChange = { triggerText = it },
                            replacementText = replacementText,
                            onReplacementChange = { replacementText = it },
                            onSaveSnippet = {
                                if (triggerText.isNotBlank() && replacementText.isNotBlank()) {
                                    bridge.upsertSnippet(
                                        SnippetRecord(
                                            trigger = triggerText.trim(),
                                            replacement = replacementText,
                                        ),
                                    )
                                    triggerText = ""
                                    replacementText = ""
                                    snippets = bridge.listSnippets()
                                    statusMessage = "Snippet saved locally."
                                }
                            },
                            conflicts = conflicts,
                            onRestoreConflict = { idx ->
                                bridge.restoreConflict(idx)
                                snippets = bridge.listSnippets()
                                conflicts = bridge.listConflicts()
                            },
                            clientIdInput = clientIdInput,
                            onClientIdChange = { clientIdInput = it },
                            passphraseInput = passphraseInput,
                            onPassphraseChange = { passphraseInput = it },
                            hostProfile = hostProfile,
                            onOpenImeDisclosure = { showImeDisclosure = true },
                            onStartOAuth = {
                                if (clientIdInput.isBlank()) {
                                    statusMessage = "Enter a Google OAuth Client ID first."
                                } else {
                                    AndroidAuthCoordinator.launchSystemBrowserPkce(context, clientIdInput)
                                    statusMessage = "Launched system browser OAuth PKCE (drive.appdata)."
                                }
                            },
                            onRequestDeleteAccount = { showDeleteConfirm = true },
                            syncAvailable = bridge.supportsDriveSync,
                            borderStroke = borderStroke,
                        )
                    }
                    items(snippets, key = { it.id }) { s ->
                        SnippetCard(
                            snippet = s,
                            borderStroke = borderStroke,
                            onDelete = {
                                bridge.deleteSnippet(s.id)
                                snippets = bridge.listSnippets()
                            },
                        )
                    }
                }
            }
        }
    }

    if (showImeDisclosure) {
        AlertDialog(
            onDismissRequest = { showImeDisclosure = false },
            title = { Text("Keyboard Service Prominent Disclosure") },
            text = {
                Text(
                    "SnipVane Keyboard uses Android InputMethodService strictly to match " +
                        "your saved trigger abbreviations locally on-device. Keystrokes stay inside " +
                        "a volatile 64-character memory buffer, are never logged to disk or sent to " +
                        "servers, and password, PIN, OTP, and incognito fields are automatically bypassed.",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        showImeDisclosure = false
                        context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
                    },
                ) {
                    Text("Agree & Open Keyboard Settings")
                }
            },
            dismissButton = {
                TextButton(onClick = { showImeDisclosure = false }) {
                    Text("Cancel")
                }
            },
        )
    }

    if (showDeleteConfirm) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("Delete Account & Synced Data") },
            text = {
                Text(
                    if (bridge.supportsDriveSync) {
                        "This permanently deletes local snippets, clears Credential Manager and " +
                            "Android Keystore keys, cancels background sync, and erases appDataFolder " +
                            "files in Google Drive."
                    } else {
                        "This permanently deletes local snippets and clears Credential Manager and " +
                            "Android Keystore keys."
                    },
                )
            },
            confirmButton = {
                Button(
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                    onClick = {
                        showDeleteConfirm = false
                        scope.launch {
                            DriveSyncWorker.cancelAllSync(context)
                            bridge.deleteAccountAndAllData(null)
                            AndroidAuthCoordinator.clearAllAuthState(context)
                            passphraseInput = ""
                            snippets = bridge.listSnippets()
                            conflicts = bridge.listConflicts()
                            statusMessage = "Local vault, Keystore secrets, and auth state erased."
                        }
                    },
                ) {
                    Text("Confirm Permanent Erasure")
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun SnippetListPane(
    snippets: List<SnippetRecord>,
    modifier: Modifier,
    borderStroke: BorderStroke?,
    onDelete: (String) -> Unit,
) {
    LazyColumn(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        items(snippets, key = { it.id }) { s ->
            SnippetCard(snippet = s, borderStroke = borderStroke, onDelete = { onDelete(s.id) })
        }
    }
}

@Composable
private fun SnippetCard(
    snippet: SnippetRecord,
    borderStroke: BorderStroke?,
    onDelete: () -> Unit,
) {
    Card(
        border = borderStroke,
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
    ) {
        Column(modifier = Modifier.padding(12.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = snippet.trigger,
                    fontFamily = FontFamily.Monospace,
                    style = MaterialTheme.typography.titleMedium,
                )
                TextButton(onClick = onDelete) {
                    Text("Delete")
                }
            }
            Text(
                text = snippet.replacement,
                fontFamily = FontFamily.Monospace,
                style = MaterialTheme.typography.bodyMedium,
            )
        }
    }
}

@Composable
private fun EditorAndCompliancePane(
    modifier: Modifier,
    paused: Boolean,
    onPausedChange: (Boolean) -> Unit,
    triggerText: String,
    onTriggerChange: (String) -> Unit,
    replacementText: String,
    onReplacementChange: (String) -> Unit,
    onSaveSnippet: () -> Unit,
    conflicts: List<ConflictEntry>,
    onRestoreConflict: (Int) -> Unit,
    clientIdInput: String,
    onClientIdChange: (String) -> Unit,
    passphraseInput: String,
    onPassphraseChange: (String) -> Unit,
    hostProfile: HostProfile,
    onOpenImeDisclosure: () -> Unit,
    onStartOAuth: () -> Unit,
    onRequestDeleteAccount: () -> Unit,
    syncAvailable: Boolean,
    borderStroke: BorderStroke?,
) {
    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Card(border = borderStroke, modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Keyboard Status", style = MaterialTheme.typography.titleSmall)
                    Switch(checked = !paused, onCheckedChange = { enabled -> onPausedChange(!enabled) })
                }
                OutlinedButton(onClick = onOpenImeDisclosure, modifier = Modifier.fillMaxWidth()) {
                    Text("Enable Keyboard (Prominent Disclosure)")
                }
            }
        }

        Card(border = borderStroke, modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Add Snippet", style = MaterialTheme.typography.titleSmall)
                OutlinedTextField(
                    value = triggerText,
                    onValueChange = onTriggerChange,
                    label = { Text("Trigger (e.g. ;sig)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = replacementText,
                    onValueChange = onReplacementChange,
                    label = { Text("Replacement ({{date}}, {{clipboard}}, $|)") },
                    minLines = 2,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    TextButton(onClick = { onReplacementChange("$replacementText{{date}}") }) { Text("{{date}}") }
                    TextButton(onClick = { onReplacementChange("$replacementText{{clipboard}}") }) { Text("{{clipboard}}") }
                    TextButton(onClick = { onReplacementChange("$replacementText$|") }) { Text("$|") }
                }
                Button(onClick = onSaveSnippet, modifier = Modifier.fillMaxWidth()) {
                    Text("Save Snippet")
                }
            }
        }

        if (conflicts.isNotEmpty()) {
            Card(border = borderStroke, modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("Conflicts (${conflicts.size})", style = MaterialTheme.typography.titleSmall)
                    conflicts.forEachIndexed { idx, c ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text("${c.trigger}: ${c.supersededReplacement}")
                            TextButton(onClick = { onRestoreConflict(idx) }) { Text("Restore") }
                        }
                    }
                }
            }
        }

        Card(border = borderStroke, modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (syncAvailable) {
                    val strategyLabel = AndroidAuthCoordinator.selectStrategy(hostProfile.hasGooglePlayServices).name
                    Text("Google Drive Sync ($strategyLabel)", style = MaterialTheme.typography.titleSmall)
                    OutlinedTextField(
                        value = clientIdInput,
                        onValueChange = onClientIdChange,
                        label = { Text("Google OAuth Client ID (drive.appdata + openid)") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    OutlinedTextField(
                        value = passphraseInput,
                        onValueChange = onPassphraseChange,
                        label = { Text("E2EE Passphrase (Argon2id + XChaCha20)") },
                        visualTransformation = PasswordVisualTransformation(),
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Button(onClick = onStartOAuth, modifier = Modifier.fillMaxWidth()) {
                        Text("Sign in & Enable Sync")
                    }
                } else {
                    // This build has no Drive transport, so it does not offer a sync it cannot do.
                    Text("Google Drive Sync", style = MaterialTheme.typography.titleSmall)
                    Text("Sync is not available in this version.", style = MaterialTheme.typography.bodySmall)
                }
                OutlinedButton(
                    onClick = onRequestDeleteAccount,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Delete Account & Synced Data")
                }
            }
        }
    }
}
