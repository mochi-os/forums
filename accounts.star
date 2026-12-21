# Copyright © 2026 Mochisoft OÜ
# SPDX-License-Identifier: AGPL-3.0-only
# This file is part of Mochi, licensed under the GNU AGPL v3 with the
# Mochi Application Interface Exception - see license.txt and license-exception.md.

# Mochi forums app: Connected accounts
# Thin wrappers around mochi.account.* API

def action_accounts_providers(a):
    capability = a.input("capability")
    a.json(mochi.account.providers(capability))

def action_accounts_list(a):
    capability = a.input("capability")
    a.json(mochi.account.list(capability))

def action_networks(a):
    """The networks the server hosts accounts on: Find offers to set up an
    ActivityPub account where a community is looked for without one."""
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    a.json({"data": {"networks": mochi.account.networks() or []}})

# The checks of the user's sign-in factors a step-up makes before a forum's
# community goes, with what it published and its followers
# (action_publish_clear, action_delete). The web and Android step-up dialogs
# drive them, as they drive the settings app's own.

def action_reauthentication_methods(a):
    """The states of the user's sign-in methods, and the factors a step-up
    must check, which a run of wrong authenticator codes can raise above
    what the states say."""
    answer = {"methods": mochi.user.methods.states()}
    if hasattr(mochi.user.methods, "required"):
        answer["required"] = mochi.user.methods.required()
    return {"data": answer}

def action_reauthentication_code(a):
    """Email the user a step-up code; the email also tells them a step-up
    was asked for."""
    reason = mochi.user.code.send()
    if reason == "too_many_codes":
        return a.error.label(429, "errors.too_many_codes")
    if reason:
        return a.error.label(400, "errors.unable_to_send_code")
    return {"data": {"ok": True}}

def action_reauthentication_code_verify(a):
    """Check an emailed step-up code: {token} once every required factor is
    checked, {remaining} while more are needed."""
    result = mochi.user.code.verify(a.input("code", ""))
    if result == None:
        return a.error.label(400, "errors.code_invalid")
    return {"data": result}

def action_reauthentication_totp(a):
    """Check an authenticator code for a step-up: {token} or {remaining}."""
    code = a.input("code")
    if not code:
        return a.error.label(400, "errors.missing_code")
    result = mochi.user.totp.verify(code)
    if type(result) != "dict":
        return a.error.label(400, "errors.reauthentication_required")
    return {"data": result}

def action_reauthentication_passkey_begin(a):
    """Begin a step-up passkey assertion."""
    return {"data": mochi.user.passkey.verify.begin()}

def action_reauthentication_passkey_finish(a):
    """Finish a step-up passkey assertion: {token} or {remaining}."""
    ceremony = a.input("ceremony")
    assertion = a.input("assertion")
    if not ceremony or not assertion:
        return a.error.label(400, "errors.missing_ceremony_or_credential")
    result = mochi.user.passkey.verify.finish(ceremony, assertion)
    if result == None:
        return a.error.label(400, "errors.reauthentication_required")
    return {"data": result}

def action_reauthentication_oauth(a):
    """The OAuth providers linked to the user, which a step-up may check."""
    return {"data": {"identities": mochi.user.oauth.list() or []}}

def action_reauthentication_oauth_begin(a):
    """Begin an OAuth step-up. challenge = base64url(sha256(verifier)); the
    client keeps the verifier for the finish. A native app names its scheme
    and gets the nonce its deep-link return carries."""
    provider = a.input("provider")
    challenge = a.input("challenge")
    if not provider or not challenge:
        return a.error.label(400, "errors.missing_provider")
    scheme = a.input("scheme")
    if scheme:
        return {"data": mochi.user.oauth.verify.begin(provider, challenge, scheme=scheme)}
    return {"data": mochi.user.oauth.verify.begin(provider, challenge)}

def action_reauthentication_oauth_finish(a):
    """The proof the OAuth popup produced, or the code a native app's
    deep-link return carried, redeemed: {token} or {remaining} once proved,
    {} while not yet, or when the code is refused."""
    verifier = a.input("verifier")
    if not verifier:
        return {"data": {}}
    code = a.input("code")
    if code:
        result = mochi.user.oauth.verify.finish(verifier, code=code)
    else:
        result = mochi.user.oauth.verify.finish(verifier)
    return {"data": result or {}}
