package com.benjaminissa.issareader.app.ui.catalogs

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.catalogs.AddCatalogForm
import com.benjaminissa.issareader.app.catalogs.AddCatalogModel
import com.benjaminissa.issareader.app.catalogs.CatalogCopy
import com.benjaminissa.issareader.app.catalogs.CatalogLibrary
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.ui.InlineTitleBar
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Symbols
import com.benjaminissa.issareader.ui.WaitingIndicator
import com.benjaminissa.issareader.ui.einkOutline
import kotlinx.coroutines.launch

/**
 * "Add a catalog": an address, what was found there, a name, and one button.
 * Pushed over the list, or over "Add your books".
 *
 * @param onAdded called once the catalog is on the list.
 */
@Composable
internal fun AddCatalogScreen(catalogs: CatalogLibrary, onBack: () -> Unit, onAdded: () -> Unit) {
    val app = LocalAppEnvironment.current.app
    val model = remember(catalogs) { AddCatalogModel(catalogs) }
    // What was typed comes back after a rotation; a password does not, and
    // what was found is looked up again.
    var typed by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(model) { if (model.address.isEmpty() && typed.isNotEmpty()) model.address = typed }
    // The effect for the address: a later keystroke cancels the look-up an
    // earlier one started.
    LaunchedEffect(model, model.address) { model.look() }
    AddCatalogContent(
        model = model,
        onAddressChange = {
            typed = it
            model.address = it
        },
        onBack = onBack,
        // On the app's scope: the catalog being signed in to is added even if
        // the reader has left the screen by the time it answers.
        onSubmit = { app.scope.launch { if (model.submit() != null) onAdded() } },
    )
}

/** The screen, given its model: what a screenshot and a test draw. */
@OptIn(ExperimentalComposeUiApi::class, ExperimentalMaterial3Api::class)
@Composable
internal fun AddCatalogContent(model: AddCatalogModel, onAddressChange: (String) -> Unit, onBack: () -> Unit, onSubmit: () -> Unit) {
    val form = model.form
    Scaffold(
        modifier = Modifier.fillMaxSize().semantics { testTagsAsResourceId = true }.testTag("screen.addCatalog"),
        containerColor = Palette.paper,
        topBar = { InlineTitleBar(CatalogCopy.ADD_CATALOG_TITLE, onBack = onBack) },
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).imePadding().verticalScroll(rememberScrollState()),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Column(
                Modifier.widthIn(max = 460.dp).fillMaxWidth().padding(horizontal = Metrics.spacing32, vertical = Metrics.spacing24),
                verticalArrangement = Arrangement.spacedBy(Metrics.spacing24),
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                    BoardLabel(CatalogCopy.ADDRESS_LABEL)
                    BoardField(
                        value = model.address,
                        onValueChange = onAddressChange,
                        label = CatalogCopy.ADDRESS_LABEL,
                        placeholder = CatalogCopy.ADDRESS_EXAMPLE,
                        modifier = Modifier.testTag("field.catalogAddress"),
                        keyboardOptions = KeyboardOptions(
                            capitalization = KeyboardCapitalization.None,
                            autoCorrectEnabled = false,
                            keyboardType = KeyboardType.Uri,
                            imeAction = ImeAction.Next,
                        ),
                    )
                    BoardCaption(CatalogCopy.ADDRESS_HELPER)
                    if (model.isCleartext) {
                        BoardCaption(CatalogCopy.NOT_ENCRYPTED, color = Palette.alert, modifier = Modifier.testTag("addCatalog.notEncrypted"))
                    }
                    if (form.finding == AddCatalogForm.Finding.Checking) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                            // E-Ink mode's indicator is the word "Working…", which the caption already says better.
                            if (!Palette.isEInk) WaitingIndicator(color = Palette.inkCaption, strokeWidth = 2.dp, size = 14.dp)
                            BoardCaption(CatalogCopy.CHECKING)
                        }
                    }
                }

                form.chip?.let { (title, detail) -> FoundChip(title, detail) }

                if (form.needsSignIn) {
                    LabelledField(
                        CatalogCopy.USERNAME_LABEL, model.username, { model.username = it }, "field.catalogUsername",
                        KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Next),
                    )
                    Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                        BoardLabel(CatalogCopy.PASSWORD_LABEL)
                        BoardField(
                            value = model.password,
                            onValueChange = { model.password = it },
                            label = CatalogCopy.PASSWORD_LABEL,
                            modifier = Modifier.testTag("field.catalogPassword"),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Next),
                            visualTransformation = PasswordVisualTransformation(),
                        )
                    }
                }

                if (form.probe != null) {
                    Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
                        LabelledField(CatalogCopy.NAME_LABEL, model.name, { model.name = it }, "field.catalogName", KeyboardOptions(imeAction = ImeAction.Done))
                        BoardCaption(CatalogCopy.NAME_HELPER)
                    }
                }

                form.problem?.let { BoardCaption(it, color = Palette.alert, modifier = Modifier.testTag("addCatalog.problem")) }

                if (form.probe != null) {
                    // The design's four more above the button.
                    Column(Modifier.padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(Metrics.spacing8 + 2.dp)) {
                        SubmitButton(form, onSubmit)
                        BoardCaption(form.caption, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
                    }
                }
            }
        }
    }
}

@Composable
private fun LabelledField(label: String, value: String, onValueChange: (String) -> Unit, tag: String, keyboardOptions: KeyboardOptions) {
    Column(verticalArrangement = Arrangement.spacedBy(Metrics.spacing8)) {
        BoardLabel(label)
        BoardField(value, onValueChange, label = label, modifier = Modifier.testTag(tag), keyboardOptions = keyboardOptions)
    }
}

/**
 * The chip that says the address answered: a tick on a green badge, what
 * was found, and whether it wants a sign-in.
 */
@Composable
private fun FoundChip(title: String, detail: String) {
    val shape = RoundedCornerShape(14.dp)
    Row(
        Modifier
            .fillMaxWidth()
            .background(Palette.surface, shape)
            .border(1.dp, Palette.border, shape)
            .padding(horizontal = 14.dp, vertical = Metrics.spacing12)
            .semantics(mergeDescendants = true) {}
            .testTag("addCatalog.found"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Metrics.spacing12),
    ) {
        Box(
            Modifier.size(32.dp).background(Palette.foundBadge, CircleShape).einkOutline(CircleShape, 1.dp),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(Symbols.checkmark), contentDescription = null, tint = Palette.foundMark, modifier = Modifier.size(20.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = BoardType.detailEmphasis, color = Palette.ink)
            Text(detail, style = BoardType.caption, color = Palette.inkSecondary)
        }
    }
}

/**
 * The one button, in whichever of its three forms the form calls for. The
 * plain-HTTP sign-in is never the filled one: it is red-edged, and its label
 * names the address the password would go to.
 */
@Composable
private fun SubmitButton(form: AddCatalogForm, onSubmit: () -> Unit) {
    if (form.action is AddCatalogForm.Action.SignInInTheClear) {
        BoardOutlinedButton(
            form.buttonTitle,
            onClick = onSubmit,
            enabled = form.canSubmit,
            working = form.isBusy,
            tone = BoardTone.WARNING,
            modifier = Modifier.testTag("button.addCatalog"),
        )
    } else {
        BoardFilledButton(
            form.buttonTitle,
            onClick = onSubmit,
            enabled = form.canSubmit,
            working = form.isBusy,
            modifier = Modifier.testTag("button.addCatalog"),
        )
    }
}
