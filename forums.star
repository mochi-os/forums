# Mochi Forums app
# Copyright © 2026 Mochisoft OÜ
# SPDX-License-Identifier: AGPL-3.0-only
# This file is part of Mochi, licensed under the GNU AGPL v3 with the
# Mochi Application Interface Exception - see license.txt and license-exception.md.

# remote_status is the status a far end's refusal is answered with here: its
# own code when that is an error status, else [code]. A 401 becomes 502: to
# every client of this server 401 means the caller's own session has ended,
# and a peer's answer says nothing about that session.
def remote_status(response, code=502):
    status = response.get("code", code)
    if type(status) == "float":
        status = int(status)
    if type(status) != "int" or status < 400 or status > 599:
        return code
    if status == 401:
        return 502
    return status

# remote_error surfaces a failed mochi.remote.request: core-authored
# transport failures (marked "transport") become a translated generic
# error with the detail kept in the server log; far-end app answers
# pass through with their label, under remote_status.
def remote_error(a, response, code=502):
    fail(a, remote_failure(response, code))

# remote_failure is a failed mochi.remote.request as the (status, label) a
# helper answers.
def remote_failure(response, code=502):
    if response.get("transport"):
        mochi.log.info("Remote transport error: %s", response.get("error", ""))
        return (remote_status(response, code), "errors.remote")
    # The remote sends a stable label key; localise it in the caller's language.
    return (remote_status(response, code), remote_key(response.get("error")))

# remote_key(value) -> the label a far end's refusal is shown under: its own key
# when that names one of this app's error labels, else errors.remote. The key is
# the peer's to choose, so a non-string, which aborted the action as a 500, or a
# key no label answers, which put the peer's own text in front of the user, is
# not shown. mochi.app.label answers an unknown key with the key itself.
def remote_key(value):
    if type(value) != "string" or not value.startswith("errors.") or len(value) > 100:
        return "errors.remote"
    if mochi.app.label(value) == value:
        return "errors.remote"
    return value

# fail answers a helper's refusal - (status, label), or (status, label,
# {arguments}) - as an action's error.
def fail(a, failure):
    if len(failure) > 2:
        a.error.label(failure[0], failure[1], **failure[2])
    else:
        a.error.label(failure[0], failure[1])

def notify(topic, object="", title="", body="", url="", event_id=""):
    mochi.service.call("notifications", "send", topic, object, title, body, url, mochi.app.label("notifications.topic." + topic.replace("/", ".")), "", "", None, event_id)

# Helper: Build a map of qid -> weight from user interests
# Interest weights are the CALLER's, so an anonymous caller gets none. A public
# action runs as the ambient owner, and mochi.interests.list() would then read
# the owner's own weights and enrich_tags would stamp them onto the response.
# The rule lives here rather than at each call site: three of the four sites had
# forgotten it.
def get_interest_map(a):
    if not a.user:
        return {}
    m = {}
    for i in mochi.interests.list():
        m[i["qid"]] = i["weight"]
    return m

# Helper: Annotate tags that match a user interest with the interest weight
def enrich_tags(tags, interest_map):
    for t in tags:
        qid = t.get("qid", "")
        if qid and qid in interest_map:
            t["interest"] = interest_map[qid]
    return tags

# Access level hierarchy: moderate > post > comment > vote > view
# Each level grants access to that operation and all operations below it.
# Only owners (with "*" access) have full management permissions.
# "none" means no access (user has no rules or explicit deny).
ACCESS_LEVELS = ["view", "vote", "comment", "post", "moderate"]

# ---- Saved posts ---- Per-user rows in this app's own database. Each stores a
# JSON snapshot of the post so the saved list renders from one local query
# without fanning out to forums that may be offline.

# List the current user's saved posts, most recently saved first.
def action_saved_list(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    rows = mochi.db.rows("select data, created from saved where user=? order by created desc", a.user.identity.id)
    posts = []
    for r in rows:
        item = json.decode(r["data"], None)
        if item:
            # "created" is the saved-at time; the post snapshot is nested under
            # "post" so its own "created" (post time) is preserved.
            posts.append({"post": item, "created": r["created"]})
    return {"data": {"saved": posts, "total": len(posts)}}

# Save a post (idempotent). "post" is the post's id; "data" is a JSON snapshot
# of the post object to render later. Re-saving an already-saved post refreshes
# the stored snapshot without changing its saved-at time. Answers (result,
# None) or (None, failure).
def saved_add(user_id, post, data):
    if not post:
        return None, (400, "errors.post_id_required")
    # Cap the stored blob: this is per-user bookmark metadata, not a document,
    # so anything beyond a few KB is malformed rather than legitimate.
    if not data or len(data) > 10000 or json.decode(data, None) == None:
        return None, (400, "errors.invalid_data")
    existing = mochi.db.row("select id from saved where user=? and post=?", user_id, post)
    if existing:
        mochi.db.execute("update saved set data=? where id=?", data, existing["id"])
    else:
        mochi.db.execute("insert or ignore into saved ( id, user, post, data, created ) values ( ?, ?, ?, ?, ? )", mochi.uid(), user_id, post, data, mochi.time.now())
    return {"saved": True}, None

def action_saved_add(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = saved_add(a.user.identity.id, a.input("post"), a.input("data"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Remove a saved post. Idempotent: removing a post that is not saved is a no-op.
def saved_remove(user_id, post):
    if not post:
        return None, (400, "errors.post_id_required")
    mochi.db.execute("delete from saved where user=? and post=?", user_id, post)
    return {"saved": False}, None

def action_saved_remove(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = saved_remove(a.user.identity.id, a.input("post"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Remove all of the current user's saved posts.
def action_saved_clear(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    mochi.db.execute("delete from saved where user=?", a.user.identity.id)
    return {"data": {"saved": True}}


# Create database
def database_upgrade(version):
    if version == 2:
        # Revoke the wildcard view/post grants that forum creation once wrote on
        # PRIVATE forums; public forums keep them.
        for f in mochi.db.rows("select id from forums"):
            entity = mochi.entity.info(f["id"])
            if not entity or entity.get("privacy", "public") != "private":
                continue
            if not mochi.entity.get(f["id"]):  # only the owner holds the grants
                continue
            mochi.access.revoke("*", "forum/" + f["id"], "view")
            mochi.access.revoke("+", "forum/" + f["id"], "post")

    if version == 3:
        # Drop the broadcast tables left in the app data DB when broadcast state
        # moved to the per-app system DB - stale copies mislead diagnosis.
        for table in ["sequence", "log", "acknowledged", "received"]:
            mochi.db.execute("drop table if exists " + table)
    if version == 4 or version == 5 or version == 6:
    	# Attachments move from core's store into this database (shared library).
    	# Both calls are idempotent, so the step is safe under any of these
    	# numbers.
        attachment_schema_create()
        attachment_migrate()

    if version == 7:
        # Drop the posts.forum / comments.forum foreign key: both create paths
        # deliberately record a submission to a forum the author does not hold
        # locally, and the owner's accept-time attachment pull resolves the
        # forum through that row. SQLite cannot drop a constraint in place, so
        # rebuild.
        mochi.db.execute("""create table posts_rebuilt (
            id text not null primary key, forum text not null, member text not null, name text not null,
            title text not null, body text not null, comments integer not null default 0,
            up integer not null default 0, down integer not null default 0,
            created integer not null, updated integer not null, edited integer not null default 0,
            status text not null default 'approved', remover text, reason text not null default '',
            locked integer not null default 0, pinned integer not null default 0 )""")
        mochi.db.execute("""insert into posts_rebuilt ( id, forum, member, name, title, body, comments, up, down, created, updated, edited, status, remover, reason, locked, pinned )
            select id, coalesce(forum, ''), member, name, title, body, comments, up, down, created, updated, edited, status, remover, reason, locked, pinned from posts""")
        mochi.db.execute("drop table posts")
        mochi.db.execute("alter table posts_rebuilt rename to posts")
        mochi.db.execute("create index if not exists posts_forum on posts( forum )")
        mochi.db.execute("create index if not exists posts_forum_status on posts( forum, status )")
        mochi.db.execute("create index if not exists posts_created on posts( created )")
        mochi.db.execute("create index if not exists posts_updated on posts( updated )")

        mochi.db.execute("""create table comments_rebuilt (
            id text not null primary key, forum text not null, post text not null, parent text not null,
            member text not null, name text not null, body text not null,
            up integer not null default 0, down integer not null default 0,
            created integer not null, edited integer not null default 0,
            status text not null default 'approved', remover text, reason text not null default '' )""")
        mochi.db.execute("""insert into comments_rebuilt ( id, forum, post, parent, member, name, body, up, down, created, edited, status, remover, reason )
            select id, coalesce(forum, ''), post, parent, member, name, body, up, down, created, edited, status, remover, reason from comments""")
        mochi.db.execute("drop table comments")
        mochi.db.execute("alter table comments_rebuilt rename to comments")
        mochi.db.execute("create index if not exists comments_forum on comments( forum )")
        mochi.db.execute("create index if not exists comments_post on comments( post )")
        mochi.db.execute("create index if not exists comments_parent on comments( parent )")
        mochi.db.execute("create index if not exists comments_created on comments( created )")

    if version == 8:
        # A comment may be anchored to one of its post's attachments: the
        # discussion stays one thread, but a remark about a particular photo
        # can say which. Empty for an ordinary comment. Idempotent via the
        # column list, since a failed step re-runs under the next number.
        if not any([c["name"] == "attachment" for c in mochi.db.table("comments")]):
            mochi.db.execute("alter table comments add column attachment text not null default ''")

    if version == 9:
        # When we last asked the forum's owner what became of our own posts and
        # comments. 0 makes every existing replica ask on its next view, which
        # is what clears a stale 'pending' left from before the owner started
        # reporting status. Idempotent via the column list.
        if not any([c["name"] == "checked" for c in mochi.db.table("forums")]):
            mochi.db.execute("alter table forums add column checked integer not null default 0")

    if version == 10:
        # The activity notifications this user has turned on, per forum.
        mochi.db.execute("create table if not exists notifications ( forum text not null, kind text not null, primary key ( forum, kind ) )")

    if version == 11:
        # The owner's closing update for a new subscriber never reached them,
        # so every subscription is still marked as filling. They are long
        # past their initial sync.
        mochi.db.execute("update forums set populated=1 where populated=0")

    if version == 12:
        # The posts this user follows: every reply in them notifies.
        mochi.db.execute("create table if not exists follows ( forum text not null, post text not null, primary key ( forum, post ) )")

    if version == 13:
        # Link posts and communities on other networks (the federation plan,
        # phase 14): a post's link, its card and its id on the network it came
        # from, a comment's id there, and the account and server-side id of a
        # community followed through a linked account.
        community_schema_create()
    if version == 14:
        # The forum as a community on the fediverse (the federation plan,
        # phase 20): the group account it is published as and its address,
        # the activities the group has taken and each member's address there.
        hosted_schema_create()
    if version == 15:
        # Communities joined as the user's own account (the federation plan,
        # phase 21): a post's sensitive mark and language, a forum's
        # sensitive mark.
        joined_schema_create()
    if version == 16:
        # The owner's last answer on what this user may do in each forum held
        # here (forum_permissions).
        permissions_schema_create()
    if version == 17:
        # A community's handle, shown where a post or comment goes out to it.
        # A community held already takes it from its address where that has
        # the form Lemmy, PieFed and Mbin give one; one read through a linked
        # account takes its own the next time it is read.
        handle_schema_create()
        for row in mochi.db.rows("select id, address from forums where account!='' and handle=''") or []:
            handle = address_handle(row["address"] or row["id"])
            if handle:
                mochi.db.execute("update forums set handle=? where id=?", handle, row["id"])
    if version == 18:
        # What a pull that runs past its own call may still prune (hold_keep).
        holdings_schema_create()
    if version == 19:
        # An attachment row's owner is its object and kind, so a comment's
        # attachments are never a post's. Every row lands as an object's; a
        # comment's rows are marked. An id both tables hold came from a peer's
        # choice, as did the comment's member and any remote row's creator, so
        # its rows stay the post's.
        attachment_schema_kind()
        mochi.db.execute("update attachments set kind='comment' where kind='object' and object in (select id from comments) and object not in (select id from posts)")
    if version == 20:
        # One row per record in a forum: a record two rows held answered for
        # whichever the lookup met first. The earliest keeps it; a later row
        # of either table lets it go, before the indexes hold the rule.
        for table, other in (("posts", "comments"), ("comments", "posts")):
            mochi.db.execute("update " + table + " set remote='' where remote!='' and exists (select 1 from " + table + " held where held.forum=" + table + ".forum and held.remote=" + table + ".remote and (held.created<" + table + ".created or (held.created=" + table + ".created and held.id<" + table + ".id)))")
            mochi.db.execute("update " + table + " set remote='' where remote!='' and exists (select 1 from " + other + " held where held.forum=" + table + ".forum and held.remote=" + table + ".remote and (held.created<" + table + ".created or (held.created=" + table + ".created and held.id<" + table + ".id)))")
        claim_schema_create()
        # What a shadowban hid (hidden_schema_create): an item of a forum this
        # user owns removed by nobody was landed removed by status_initial.
        hidden_schema_create()
        for f in mochi.db.rows("select id from forums") or []:
            if mochi.text.valid(f["id"], "entity") and mochi.entity.get(f["id"]):
                mochi.db.execute("update posts set hidden=1 where forum=? and status='removed' and coalesce(remover, '')=''", f["id"])
                mochi.db.execute("update comments set hidden=1 where forum=? and status='removed' and coalesce(remover, '')=''", f["id"])
    if version == 21:
        # A group's "No access" is one "*" deny, which core takes as a veto
        # over every group's grant on the forum (access_exclude): a group
        # given none before, a deny of each level, is written so again.
        for f in mochi.db.rows("select id from forums") or []:
            if mochi.text.valid(f["id"], "entity") and mochi.entity.get(f["id"]):
                access_veto("forum/" + f["id"])
    if version == 22:
        # The access notices forums not held here raised are counted here,
        # where the count lasts, rather than in the cache by the sender's peer.
        notices_schema_create()
    if version == 23:
        # The people a post or comment names as mentioned, by the ids its
        # writer picked: a held post is told of them on approval by id. A row
        # kept before reads as naming none, matched by name.
        mentions_schema_create()
    if version == 24:
        # An access notice told through another of its owner's forums is
        # counted against that forum, under a ceiling of its own.
        relay_schema_create()

# relay_schema_create() adds the forum an access notice was told through
# (access_granted_counted), '' for one its own forum told, at creation and by
# the migration alike.
def relay_schema_create():
    if not any([c["name"] == "relay" for c in mochi.db.table("notices")]):
        mochi.db.execute("alter table notices add column relay text not null default ''")
    mochi.db.execute("create index if not exists notices_relay_created on notices( relay, created )")

# mentions_schema_create() adds the people a post or comment names as
# mentioned: the ids its writer picked, as a JSON list, or '' where the
# writer's client sent none and the text is matched by name (mention_reaches),
# at creation and by the migration alike.
def mentions_schema_create():
    for table in ("posts", "comments"):
        if not any([c["name"] == "mentions" for c in mochi.db.table(table)]):
            mochi.db.execute("alter table " + table + " add column mentions text not null default ''")

# notices_schema_create() lays the table of when each access notice that is
# only its sender's word was raised (access_granted_counted), kept for an hour.
def notices_schema_create():
    mochi.db.execute("create table if not exists notices ( created integer not null )")
    mochi.db.execute("create index if not exists notices_created on notices( created )")

# hidden_schema_create() adds whether a removed post or comment was hidden by
# its author's shadowban rather than removed by a moderator (status_seen), at
# creation and by the migration alike.
def hidden_schema_create():
    for table in ("posts", "comments"):
        if not any([c["name"] == "hidden" for c in mochi.db.table(table)]):
            mochi.db.execute("alter table " + table + " add column hidden integer not null default 0")

# claim_schema_create() adds the fediverse address a member's submission
# claims published a row's record, held until the record reaches the group's
# inbox (group_claim), and one row per record in each table of a forum, at
# creation and by the migration alike.
def claim_schema_create():
    for table in ("posts", "comments"):
        if not any([c["name"] == "claim" for c in mochi.db.table(table)]):
            mochi.db.execute("alter table " + table + " add column claim text not null default ''")
    mochi.db.execute("create unique index if not exists posts_remote on posts( forum, remote ) where remote!=''")
    mochi.db.execute("create unique index if not exists comments_remote on comments( forum, remote ) where remote!=''")

def database_create():
    mochi.db.execute("""create table if not exists forums (
        id text not null primary key, name text not null, members integer not null default 0, updated integer not null,
        server text not null default '',
        moderation_posts integer not null default 0, moderation_comments integer not null default 0,
        moderation_new integer not null default 0, new_user_days integer not null default 0,
        post_limit integer not null default 0, comment_limit integer not null default 0,
        limit_window integer not null default 3600, fingerprint text not null default '',
        ai_mode text not null default '', ai_account integer not null default 0,
        ai_prompt_tag text not null default '', ai_prompt_score text not null default '',
        banner text not null default '', sort text not null default '',
        synced integer not null default 0,
        checked integer not null default 0,
        populated integer not null default 1,
        account text not null default '', community text not null default '' )""")
    mochi.db.execute("create index if not exists forums_name on forums( name )")
    mochi.db.execute("create index if not exists forums_updated on forums( updated )")
    mochi.db.execute("create index if not exists forums_fingerprint on forums( fingerprint )")

    mochi.db.execute("create table if not exists members ( forum references forums( id ), id text not null, name text not null default '', subscribed integer not null default 0, primary key ( forum, id ) )")
    mochi.db.execute("create index if not exists members_id on members( id )")

    # The activity notifications this user has turned on, per forum: one row
    # per kind in NOTIFICATION_KINDS. None by default.
    mochi.db.execute("create table if not exists notifications ( forum text not null, kind text not null, primary key ( forum, kind ) )")

    # The posts this user follows: every reply in them notifies. A post is
    # followed on creating it or commenting on it, and by choice.
    mochi.db.execute("create table if not exists follows ( forum text not null, post text not null, primary key ( forum, post ) )")

    mochi.db.execute("""create table if not exists posts (
        id text not null primary key, forum text not null, member text not null, name text not null,
        title text not null, body text not null, comments integer not null default 0,
        up integer not null default 0, down integer not null default 0,
        created integer not null, updated integer not null, edited integer not null default 0,
        status text not null default 'approved', remover text, reason text not null default '',
        locked integer not null default 0, pinned integer not null default 0,
        url text not null default '', thumbnail text not null default '', embed text not null default '',
        remote text not null default '' )""")
    mochi.db.execute("create index if not exists posts_forum on posts( forum )")
    mochi.db.execute("create index if not exists posts_forum_status on posts( forum, status )")
    mochi.db.execute("create index if not exists posts_created on posts( created )")
    mochi.db.execute("create index if not exists posts_updated on posts( updated )")

    mochi.db.execute("""create table if not exists comments (
        id text not null primary key, forum text not null, post text not null, parent text not null,
        member text not null, name text not null, body text not null,
        up integer not null default 0, down integer not null default 0,
        created integer not null, edited integer not null default 0,
        status text not null default 'approved', remover text, reason text not null default '',
        attachment text not null default '', remote text not null default '' )""")
    mochi.db.execute("create index if not exists comments_forum on comments( forum )")
    mochi.db.execute("create index if not exists comments_post on comments( post )")
    mochi.db.execute("create index if not exists comments_parent on comments( parent )")
    mochi.db.execute("create index if not exists comments_created on comments( created )")

    mochi.db.execute("create table if not exists votes ( forum references forums( id ), post text not null, comment text not null default '', voter text not null, vote text not null, primary key ( forum, post, comment, voter ) )")
    mochi.db.execute("create index if not exists votes_post on votes( post )")
    mochi.db.execute("create index if not exists votes_comment on votes( comment )")
    mochi.db.execute("create index if not exists votes_voter on votes( voter )")

    # Moderation tables
    mochi.db.execute("""create table if not exists moderation (
        id text primary key, forum text not null, moderator text not null, action text not null,
        type text not null, target text not null, author text, reason text not null default '',
        created integer not null )""")
    mochi.db.execute("create index if not exists moderation_forum on moderation( forum )")
    mochi.db.execute("create index if not exists moderation_created on moderation( created )")

    mochi.db.execute("""create table if not exists restrictions (
        forum text not null, user text not null, type text not null, reason text not null default '',
        moderator text not null, expires integer, created integer not null,
        primary key ( forum, user ) )""")
    mochi.db.execute("create index if not exists restrictions_user on restrictions( user )")

    mochi.db.execute("""create table if not exists reports (
        id text primary key, forum text not null, reporter text not null, type text not null,
        target text not null, author text not null, reason text not null,
        details text not null default '', status text not null default 'pending',
        resolver text, action text, created integer not null, resolved integer )""")
    mochi.db.execute("create index if not exists reports_forum on reports( forum )")
    mochi.db.execute("create index if not exists reports_status on reports( status )")
    mochi.db.execute("create index if not exists reports_target on reports( type, target )")

    mochi.db.execute("create table if not exists rss ( token text not null primary key, entity text not null, mode text not null, created integer not null, unique(entity, mode) )")
    mochi.db.execute("create index if not exists rss_entity on rss( entity )")

    mochi.db.execute("create table if not exists tags ( id text not null primary key, object text not null, label text not null, qid text not null default '', relevance real not null default 0.0, source text not null default 'manual' )")
    mochi.db.execute("create index if not exists tags_object on tags( object )")
    mochi.db.execute("create index if not exists tags_label on tags( label )")
    mochi.db.execute("create index if not exists tags_qid on tags( qid )")

    mochi.db.execute("create table if not exists score_cache (forum text not null, post text not null, score integer not null default 0, computed integer not null default 0, primary key (forum, post))")
    mochi.db.execute("create index if not exists score_cache_forum on score_cache(forum, computed)")

    mochi.db.execute("create table if not exists settings ( id integer primary key check ( id = 1 ), sort text not null default '' )")
    mochi.db.execute("insert or ignore into settings ( id, sort ) values ( 1, '' )")

    mochi.db.execute("create table if not exists saved ( id text not null primary key, user text not null, post text not null, data text not null default '', created integer not null, unique ( user, post ) )")
    mochi.db.execute("create index if not exists saved_user_created on saved( user, created )")

    # Attachments now live in this database, owned by the shared library.
    attachment_schema_create()
    attachment_schema_kind()
    hosted_schema_create()
    joined_schema_create()
    permissions_schema_create()
    handle_schema_create()
    holdings_schema_create()
    hidden_schema_create()
    claim_schema_create()
    notices_schema_create()
    mentions_schema_create()
    relay_schema_create()



def get_forum(forum_id):
    forum = mochi.db.row("select * from forums where id=?", forum_id)
    if not forum:
        # Try to find by fingerprint
        forum = mochi.db.row("select * from forums where fingerprint=?", forum_id)
    return forum

# Send a subscribe/unsubscribe to an owner whose entity may not resolve (private
# entities never list, public entries expire offline). A stored "p2p/<peer>"
# server pins the queue row to that peer so the send parks until it reconnects;
# hostname servers still route via the directory.
def registration_send(server, headers, content):
    peer = server[len("p2p/"):] if server and server.startswith("p2p/") else ""
    if peer:
        mochi.message.send.peer(peer, headers, content)
    else:
        mochi.message.send(headers, content)

# The fields of a forum row anyone may be shown: the forum's own, and those an
# answer works out for its caller. `populated` is among them: the clients show
# a loading state while a new subscription is still filling.
FORUM_PUBLIC = ["id", "name", "fingerprint", "members", "updated", "banner", "banner_html",
                "address", "handle", "sensitive", "populated", "can_manage", "can_post", "can_moderate"]

# strip_forum_config(forum, own=True) -> a forum row as a reader is shown it.
# own, a caller who is the user whose database holds the row, keeps all of it
# but the configuration the owner-gated settings actions serve (moderation
# thresholds, rate limits, AI prompts) and the replica's bookkeeping; their
# own sort for the forum, AI mode and the accounts it is read or published
# through are theirs to see. Anyone else - an anonymous reader, who runs with
# the owner's storage, or a member asking over P2P - is shown FORUM_PUBLIC
# alone, in a new dict; own mutates and returns the row.
def strip_forum_config(forum, own=True):
    if not own:
        return {key: forum[key] for key in FORUM_PUBLIC if key in forum}
    for key in ["moderation_posts", "moderation_comments", "moderation_new",
                "new_user_days", "post_limit", "comment_limit", "limit_window",
                "ai_prompt_tag", "ai_prompt_score", "ai_account",
                "server", "synced", "checked"]:
        forum.pop(key, None)
    return forum

# Resolve a client-supplied attachment order into ids. "new:N" indexes this
# request's uploads; anything else must already belong to this object. Unknown
# ids are dropped: attachment_move is scoped to the database, not the object, so
# a foreign id could perturb another object's ranks.
def resolve_attachment_order(order, current_ids, new_attachments):
    final_order = []
    for item in order:
        if type(item) != "string":
            continue
        if item.startswith("new:"):
            index = int(item[4:]) if mochi.text.valid(item[4:], "natural") else len(new_attachments)
            if index < len(new_attachments):
                final_order.append(new_attachments[index]["id"])
        elif item in current_ids:
            final_order.append(item)
    return final_order


# comment_anchor reduces a caller's attachment reference to one this post holds,
# else "". Ids from another post or forum are refused, on HTTP actions and P2P
# events alike.
def comment_anchor(post_id, forum_id, value):
    if type(value) != "string" or not value:
        return ""
    if not attachment_identifier(value):
        return ""
    for att in attachment_list(post_id, forum_id):
        if att["id"] == value:
            return value
    return ""

# comment_anchor_name resolves an anchored comment's attachment to a display
# name (its caption when it has one, else the file name), so a client never
# shows the raw id. Empty for an unanchored comment or one whose attachment
# has since gone.
def comment_anchor_name(comment):
    anchor = comment.get("attachment", "")
    if not anchor:
        return ""
    att = attachment_get(anchor)
    if not att:
        return ""
    return att.get("caption") or att.get("name", "")

# comment_anchor_caption is the anchored attachment's caption alone - "" when
# it has none - so a client can show a caption as text but keep a bare file
# name to a hover: readers care what an image is, rarely what it was called.
def comment_anchor_caption(comment):
    anchor = comment.get("attachment", "")
    if not anchor:
        return ""
    att = attachment_get(anchor)
    if not att:
        return ""
    return att.get("caption", "")

# comment_anchors_prune unanchors every comment on post whose attachment is
# no longer among the post's rows. Run after an edit removes attachments, on
# whichever host applied the removal.
def comment_anchors_prune(post_id, forum_id):
    kept = [att["id"] for att in attachment_list(post_id, forum_id)]
    for c in mochi.db.rows("select id, attachment from comments where post=? and attachment!=''", post_id):
        if c["attachment"] not in kept:
            mochi.db.execute("update comments set attachment='' where id=?", c["id"])

# Captions for the files an edit uploads, aligned with the upload order the
# "new:N" placeholders in `order` name. A companion to resolve_attachment_order
# for the same reason it exists: one walk, not a copy per edit path.
def resolve_attachment_captions(order, captions):
    total = 0
    for item in order:
        if type(item) == "string" and item.startswith("new:"):
            total += 1
    return [captions.get("new:" + str(i), "") for i in range(total)]


# Batch the per-post enrichment (comment counts, tags, caller's votes) for a
# list view in three whole-page queries; the IN clauses are bounded by the page
# limit.
def enrich_posts_batch(posts, user_id, moderator):
    ids = [p["id"] for p in posts]
    counts = {}
    tags = {}
    votes = {}
    if not ids:
        return counts, tags, votes
    places = ", ".join(["?" for _ in ids])
    if moderator:
        rows = mochi.db.rows("select post, count(*) as cnt from comments where post in (" + places + ") group by post", *ids)
    else:
        rows = mochi.db.rows("select post, count(*) as cnt from comments where post in (" + places + ") and (status='approved' or (status='pending' and member=?)) group by post", *(ids + [user_id or ""]))
    for row in rows or []:
        counts[row["post"]] = row["cnt"]
    for row in mochi.db.rows("select object, id, label, qid, source, relevance from tags where object in (" + places + ")", *ids) or []:
        tags.setdefault(row["object"], []).append(row)
    if user_id:
        for row in mochi.db.rows("select post, vote from votes where comment='' and voter=? and post in (" + places + ")", *([user_id] + ids)) or []:
            votes[row["post"]] = row["vote"]
    return counts, tags, votes


# Coerce a peer-supplied value to a non-negative integer: it lands in a column
# ORDER BY sorts on (counts, timestamps), and Starlark has no try/except for a
# malformed value.
def number(value):
    if type(value) in ["int", "float"]:
        return int(value) if value >= 0 else 0
    if type(value) == "string" and mochi.text.valid(value, "integer"):
        n = int(value)
        return n if n >= 0 else 0
    return 0


def count_content(e, key):
    return number(e.content(key))

# edited_clean(value) -> when an owner's edit event says the edit was made: its
# time where that is a number no later than a day ahead, as a post's creation
# time is held, 0 for a row a correction puts back unedited; else now. The
# column is sorted and formatted as a time, and the value is the peer's.
def edited_clean(value):
    now = mochi.time.now()
    if type(value) not in ("int", "float") or value < 0 or value > now + 86400:
        return now
    return int(value)


# Resolve a set of member ids to their display names in one query, so a
# moderation view doesn't issue a per-row `select name from members`. Returns
# {id: name} for every id that has a member row (the name may be ""); the caller
# keeps its own entity.name fallback for ids not present.
def member_names(forum_id, ids):
    unique = []
    for i in ids:
        if i and i not in unique:
            unique.append(i)
    if not unique:
        return {}
    placeholders = ",".join(["?"] * len(unique))
    rows = mochi.db.rows("select id, name from members where forum=? and id in (" + placeholders + ")", forum_id, *unique) or []
    names = {}
    for r in rows:
        names[r["id"]] = r["name"]
    return names

# people_names(forum_id, ids) -> {id: name} for the people the moderation
# lists name: as the forum's members table names them, else as this server or
# the directory names the entity (someone who left, was removed, or was
# restricted without joining), else, for a person on another network, as
# their latest post or comment here names them. An id none of these names is
# left out, and the client shows it as unknown: never the id itself.
def people_names(forum_id, ids):
    names = {}
    for id, name in member_names(forum_id, ids).items():
        if name:
            names[id] = name
    for id in ids:
        if not id or type(id) != "string" or id in names:
            continue
        name = None
        if mochi.text.valid(id, "entity"):
            name = mochi.entity.name(id)
        elif remote_ok(id):
            row = mochi.db.row("select name, created from posts where forum=? and member=? union all select name, created from comments where forum=? and member=? order by created desc limit 1", forum_id, id, forum_id, id)
            name = row["name"] if row else None
        if name:
            names[id] = name
    return names


# comment_descendants(forum_id, post_id, parent_id) returns every descendant
# comment id of parent_id, in one query rather than one per level. The delete
# paths (owner action and P2P submit) both need it; keeping one copy means the
# tree walk and its query cannot drift between them.
def comment_descendants(forum_id, post_id, parent_id):
    children = {}
    for row in mochi.db.rows("select id, parent from comments where forum=? and post=?", forum_id, post_id) or []:
        children.setdefault(row["parent"], []).append(row["id"])
    ids = []
    def walk(id):
        for child in children.get(id, []):
            ids.append(child)
            walk(child)
    walk(parent_id)
    return ids

# comments_purge(forum_id, post_id, ids, sender="") deletes the comments of the
# forum's post that ids names, each with its tags, attachments and votes, then
# touches and recounts the post and tells the open pages, as sender. An id the
# forum does not hold under the post is skipped. Answers the ids deleted: the
# one comment delete every path runs, so what a delete removes and the list it
# announces to the members are the same.
def comments_purge(forum_id, post_id, ids, sender=""):
    deleted = []
    if type(ids) not in ("list", "tuple") or type(post_id) != "string":
        return deleted
    seen = {}
    for id in ids:
        if type(id) != "string" or id in seen:
            continue
        seen[id] = True
        if not mochi.db.exists("select 1 from comments where id=? and forum=? and post=?", id, forum_id, post_id):
            continue
        mochi.db.execute("delete from tags where object=?", id)
        attachment_clear(id, kind="comment")  # attachment-ok: a comment of this forum's post (checked above), for a gated caller
        mochi.db.execute("delete from votes where forum=? and comment=?", forum_id, id)
        mochi.db.execute("delete from comments where id=? and forum=?", id, forum_id)
        deleted.append(id)
    if deleted:
        now = mochi.time.now()
        mochi.db.execute("update posts set updated=? where id=? and forum=?", now, post_id, forum_id)
        recount_post_comments(post_id)
        mochi.db.execute("update forums set updated=? where id=?", now, forum_id)
        broadcast_websocket(forum_id, {"type": "comment/delete", "forum": forum_id, "post": post_id, "comment": deleted[0], "sender": sender})
    return deleted

# comment_purge(forum_id, comment, sender="") deletes a comment with every reply
# under it, through comments_purge; answers the ids deleted.
def comment_purge(forum_id, comment, sender=""):
    ids = [comment["id"]] + comment_descendants(forum_id, comment["post"], comment["id"])
    return comments_purge(forum_id, comment["post"], ids, sender)

# post_purge(forum_id, post_id, sender="", copies=False) deletes a post the
# forum holds with everything hung on it - its comments with their tags,
# attachments and votes, its own tags, attachments and votes, follows and
# cached score - and tells the open pages, as sender. copies takes only the
# forum's copies of attachments and leaves the user's own files: a pull's
# prune acts on an absence, not on a delete, and takes nothing the user
# posted. The one post delete every path runs; each caller keeps its own
# authorisation and fan-out. Answers whether the forum held the post.
def post_purge(forum_id, post_id, sender="", copies=False):
    if not mochi.db.exists("select 1 from posts where id=? and forum=?", post_id, forum_id):
        return False
    for row in mochi.db.rows("select id from comments where forum=? and post=?", forum_id, post_id) or []:
        mochi.db.execute("delete from tags where object=?", row["id"])
        attachments_purge(forum_id, row["id"], "comment", copies)
    mochi.db.execute("delete from votes where forum=? and post=?", forum_id, post_id)
    mochi.db.execute("delete from comments where forum=? and post=?", forum_id, post_id)
    mochi.db.execute("delete from tags where object=?", post_id)
    attachments_purge(forum_id, post_id, "object", copies)
    mochi.db.execute("delete from follows where forum=? and post=?", forum_id, post_id)
    mochi.db.execute("delete from score_cache where forum=? and post=?", forum_id, post_id)
    mochi.db.execute("delete from posts where id=? and forum=?", post_id, forum_id)
    mochi.db.execute("update forums set updated=? where id=?", mochi.time.now(), forum_id)
    broadcast_websocket(forum_id, {"type": "post/delete", "forum": forum_id, "post": post_id, "sender": sender})
    return True

# attachments_purge(forum_id, object, kind, copies) deletes the attachments of
# a post ("object") or comment ("comment"): every row with the user's own
# files, or with copies only the forum's copies.
def attachments_purge(forum_id, object, kind, copies):
    if copies:
        replica_attachments_drop(forum_id, object, kind)
    else:
        attachment_clear(object, kind=kind)  # attachment-ok: callers delete a post or comment they were allowed to

# reason_clean(reason) -> a moderation reason as it is stored and sent: a
# string, capped as cap_text caps one. Anything else, as a peer may send, is no
# reason.
def reason_clean(reason):
    return cap_text(reason) if type(reason) == "string" else ""

# post_status_set(forum_id, post, status, remover=None, reason="", sender="")
# moves a post the forum holds to status, touches it and tells the open pages,
# as sender. A removal records who removed it and why where remover is given,
# and leaves both as they are where it is None (an author's copy told only the
# status); any other status clears them. A moderator's removal or any other
# status ends what a shadowban hid (hidden): the author is then shown what it
# is. Answers the reason as stored. Every path that moves a post's status runs
# it, so each reaches the open pages.
def post_status_set(forum_id, post, status, remover=None, reason="", sender=""):
    reason = reason_clean(reason)
    now = mochi.time.now()
    if status == "removed":
        if remover != None:
            mochi.db.execute("update posts set status='removed', remover=?, reason=?, hidden=0, updated=? where id=? and forum=?", remover, reason, now, post["id"], forum_id)
        else:
            mochi.db.execute("update posts set status='removed', updated=? where id=? and forum=?", now, post["id"], forum_id)
        frame = "post/remove"
    else:
        mochi.db.execute("update posts set status=?, remover=null, reason='', hidden=0, updated=? where id=? and forum=?", status, now, post["id"], forum_id)
        frame = "post/restore" if post.get("status") == "removed" and status == "approved" else "post/status"
    broadcast_websocket(forum_id, {"type": frame, "forum": forum_id, "post": post["id"], "status": status, "sender": sender})
    return reason

# comment_status_set(forum_id, comment, status, remover=None, reason="",
# sender="") is post_status_set for a comment: it also recounts the post's
# comments, which count every comment not removed, so the stored count follows
# a status moved by any path - a moderator's, a report's, a replica's.
def comment_status_set(forum_id, comment, status, remover=None, reason="", sender=""):
    reason = reason_clean(reason)
    if status == "removed":
        if remover != None:
            mochi.db.execute("update comments set status='removed', remover=?, reason=?, hidden=0 where id=? and forum=?", remover, reason, comment["id"], forum_id)
        else:
            mochi.db.execute("update comments set status='removed' where id=? and forum=?", comment["id"], forum_id)
        frame = "comment/remove"
    else:
        mochi.db.execute("update comments set status=?, remover=null, reason='', hidden=0 where id=? and forum=?", status, comment["id"], forum_id)
        frame = "comment/restore" if comment.get("status") == "removed" and status == "approved" else "comment/status"
    mochi.db.execute("update posts set updated=? where id=? and forum=?", mochi.time.now(), comment["post"], forum_id)
    recount_post_comments(comment["post"])
    broadcast_websocket(forum_id, {"type": frame, "forum": forum_id, "post": comment["post"], "comment": comment["id"], "status": status, "sender": sender})
    return reason

# member_votes_drop(forum_id, member_id) deletes the votes of a member leaving
# a forum, re-derives the counts of everything they voted on and, on a forum
# this user owns, tells the members and the open pages the new counts. The
# caller takes the member off the roster first, so the counts go to those who
# stay without naming the one who left.
def member_votes_drop(forum_id, member_id):
    affected = mochi.db.rows("select distinct post, comment from votes where forum=? and voter=?", forum_id, member_id) or []
    mochi.db.execute("delete from votes where forum=? and voter=?", forum_id, member_id)
    announce = owned(forum_id)
    for vote in affected:
        if vote["comment"]:
            recount_comment_votes(vote["comment"])
            row = mochi.db.row("select id, post, up, down from comments where id=? and forum=?", vote["comment"], forum_id)
            if row and announce:
                broadcast_event(forum_id, "comment/update", {"id": row["id"], "post": row["post"], "up": row["up"], "down": row["down"]})
                broadcast_websocket(forum_id, {"type": "comment/update", "forum": forum_id, "post": row["post"], "comment": row["id"]})
        else:
            recount_post_votes(vote["post"])
            row = mochi.db.row("select id, up, down from posts where id=? and forum=?", vote["post"], forum_id)
            if row and announce:
                broadcast_event(forum_id, "post/update", {"id": row["id"], "up": row["up"], "down": row["down"]})
                broadcast_websocket(forum_id, {"type": "post/update", "forum": forum_id, "post": row["id"]})


# The attachment shape every fan-out of a post or comment puts on the wire and
# event_post_create_event / event_comment_create_event read back. Built from the
# stored rows, so a subscriber is only ever told of attachments the owner holds,
# with the captions it holds for them.
def attachments_wire(object, kind="object"):
    return [{"id": att["id"], "name": att["name"], "size": att["size"],
             "content_type": att.get("content_type", ""), "caption": att.get("caption", ""),
             "description": att.get("description", ""), "rank": att.get("rank", 0),
             "created": att["created"]} for att in attachment_list(object, kind=kind)]

# The most tags a member's submission may give a post: the help app gives one,
# and nobody tagging by hand gives a post more.
TAGS_SUBMIT = 10

# The most tags one post/create event carries, or a member stores from one.
TAGS_EVENT = 50

# tags_wire(object) -> the tags a post holds, as a post/create event carries
# them.
def tags_wire(object):
    rows = mochi.db.rows("select id, label, qid, relevance, source from tags where object=?", object) or []
    return [{"id": row["id"], "label": row["label"], "qid": row["qid"], "relevance": row["relevance"], "source": row["source"]} for row in rows[:TAGS_EVENT]]

# post_wire(post) -> the post/create event for a post the forum holds, built
# from its stored row, attachment rows and tags. Every path that fans a post
# out sends it - a direct create, a member's submission, an approval, the
# community's inbox - so none can leave a field out.
def post_wire(post):
    data = link_fields({
        "id": post["id"],
        "member": post["member"],
        "name": post["name"],
        "title": post["title"],
        "body": post["body"],
        "created": post["created"],
        "edited": post.get("edited", 0),
        "up": post.get("up", 0),
        "down": post.get("down", 0),
        "comments": post.get("comments", 0),
        "sensitive": post.get("sensitive", 0),
        "language": post.get("language", ""),
    }, (post.get("url", ""), post.get("thumbnail", ""), post.get("embed", "")))
    # A record a member's submit only claims goes once the group's inbox shows
    # it (group_confirm).
    if post.get("remote") and not post.get("claim"):
        data["remote"] = post["remote"]
    # The people its writer picked as mentioned, which subscribers keep with
    # their copy; none where the writer's client sent none.
    mentions = mention_ids(post.get("mentions", ""))
    if mentions != None:
        data["mentions"] = mentions
    attachments = attachments_wire(post["id"])
    if attachments:
        data["attachments"] = attachments
    tags = tags_wire(post["id"])
    if tags:
        data["tags"] = tags
    return data

# comment_wire(comment) is post_wire for a comment.
def comment_wire(comment):
    data = {
        "id": comment["id"],
        "post": comment["post"],
        "parent": comment.get("parent", ""),
        "member": comment["member"],
        "name": comment["name"],
        "body": comment["body"],
        "created": comment["created"],
        "edited": comment.get("edited", 0),
        "up": comment.get("up", 0),
        "down": comment.get("down", 0),
        "attachment": comment.get("attachment", ""),
    }
    if comment.get("remote") and not comment.get("claim"):
        data["remote"] = comment["remote"]
    mentions = mention_ids(comment.get("mentions", ""))
    if mentions != None:
        data["mentions"] = mentions
    attachments = attachments_wire(comment["id"], kind="comment")
    if attachments:
        data["attachments"] = attachments
    return data

# tag_land(forum_id, object_id, tag) stores one tag the forum's owner sent,
# on a post or comment of that forum, held to what the owner's own paths
# accept: a compromised or buggy owner cannot push a megabyte label, markup or
# a non-numeric relevance into the replica. Answers whether it was stored.
def tag_land(forum_id, object_id, tag):
    if type(tag) != "dict":
        return False
    tag_id = tag.get("id")
    if not mochi.text.valid(tag_id, "id"):
        return False
    label = validate_tag(tag.get("label"))
    if not label:
        return False
    # A manual tag carries no qid; only the tagger's name a topic.
    qid = tag.get("qid") or ""
    if qid and (type(qid) != "string" or not mochi.text.valid(qid, "line")):
        return False
    relevance = tag.get("relevance") or 0
    if type(relevance) not in ["int", "float"]:
        relevance = 0
    source = tag.get("source") or "manual"
    if not mochi.text.valid(source, "name"):
        source = "manual"
    # Only an object of the sending forum, so another forum the user takes
    # cannot hang tags on this forum's rows.
    if type(object_id) != "string" or not (mochi.db.exists("select 1 from posts where id=? and forum=?", object_id, forum_id) or mochi.db.exists("select 1 from comments where id=? and forum=?", object_id, forum_id)):
        return False
    # No more on one object than a post/create event may carry, however many
    # tag/add events the owner sends.
    if not mochi.db.exists("select 1 from tags where id=?", tag_id):
        held = mochi.db.row("select count(*) as count from tags where object=?", object_id)
        if held and held["count"] >= TAGS_EVENT:
            return False
    mochi.db.execute("insert or ignore into tags (id, object, label, qid, relevance, source) values (?, ?, ?, ?, ?, ?)", tag_id, object_id, label, qid, relevance, source)
    mochi.db.commit.fire("tags", "insert", tag_id)
    return True

# tags_land(forum_id, object_id, tags) stores the tags a post/create event
# carries, as many as one may.
def tags_land(forum_id, object_id, tags):
    if type(tags) not in ("list", "tuple"):
        return
    for tag in tags[:TAGS_EVENT]:
        tag_land(forum_id, object_id, tag)

# attachments_edit(object, entity, kind, order, save) applies an edit's
# attachments on the forum's owner: the request's uploads are kept, and where
# order is given ("<id>" for an attachment held, "new:<index>" for an upload)
# only what it names stays, in that order; an empty one drops them all. None
# leaves them as they are.
def attachments_edit(object, entity, kind, order, save):
    current = [att["id"] for att in attachment_list(object, entity, kind=kind)]
    uploads = save(object)
    if order == None:
        return
    final = resolve_attachment_order(order, current, uploads)
    for id in current:
        if id not in final:
            attachment_delete(id)  # attachment-ok: the object's own rows, for an edit its caller allowed
    for i, id in enumerate(final):
        attachment_move(id, i + 1)  # attachment-ok: the object's own rows and uploads, for an edit its caller allowed

# attachments_submit(object, entity, kind, order, save, held=True) keeps an
# edit's uploads here and answers the fields its edit/submit event carries for
# the forum's owner to apply: the uploads' rows, and where order is given, the
# final order and what it drops. A copy this user holds takes the change at
# once. One they do not hold (held False) has no rows to resolve the order
# against, so its ids go as named, for the owner to bound to the object's own.
def attachments_submit(object, entity, kind, order, save, held=True):
    current = [att["id"] for att in attachment_list(object, entity, kind=kind)] if held else []
    uploads = save(object)
    fields = {}
    if uploads:
        fields["attachments"] = [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "caption": att.get("caption", ""), "rank": att.get("rank", 0), "created": att.get("created", 0)} for att in uploads]
    if order == None:
        return fields
    if held:
        final = resolve_attachment_order(order, current, uploads)
    else:
        final = []
        for item in order:
            if type(item) != "string":
                continue
            if item.startswith("new:"):
                index = int(item[4:]) if mochi.text.valid(item[4:], "natural") else len(uploads)
                if index < len(uploads):
                    final.append(uploads[index]["id"])
            else:
                final.append(item)
    dropped = [id for id in current if id not in final]
    fields["order"] = final
    fields["delete"] = dropped
    if held:
        for id in dropped:
            attachment_delete(id)  # attachment-ok: the object's own rows, for an edit its caller allowed
        for i, id in enumerate(final):
            attachment_move(id, i + 1)  # attachment-ok: the object's own rows and uploads, for an edit its caller allowed
    return fields

# attachments_apply(e, sender, object, forum_id, kind) applies a member's
# edit/submit to the attachments of an object of a forum we own: the uploads'
# rows are taken in from the sender while it is online, and where the event
# names an order, only the object's own attachments it names stay, in that
# order - an id of any other object is dropped, as attachment_move would move
# it within that object. Answers whether an order was applied.
def attachments_apply(e, sender, object, forum_id, kind):
    uploads = e.content("attachments")
    if uploads:
        attachment_accept(uploads, sender, object, forum_id, kind=kind)
    order = e.content("order")
    if type(order) not in ("list", "tuple"):
        return False
    current = [att["id"] for att in attachment_list(object, forum_id, kind=kind)]
    order = [id for id in order if id in current]
    for id in current:
        if id not in order:
            attachment_delete(id)  # attachment-ok: the object's own rows, for an edit whose sender its caller checked
    for i, id in enumerate(order):
        attachment_move(id, i + 1)  # attachment-ok: as above
    return True

# attachments_replace(e, object, kind) gives an object the attachment rows an
# owner's edit event carries, where it carries a list: the owner holds the
# object's attachments, so one the list leaves out goes. Answers whether the
# event carried one.
def attachments_replace(e, object, kind):
    rows = e.content("attachments")
    if rows == None:
        return False
    attachment_clear(object, kind=kind)  # attachment-ok: callers hold the sender to the forum, and the object to the forum
    if rows:
        attachment_store(rows, e.header("from"), object, kind=kind)  # attachment-ok: as above
    return True


# identifier_held(id) reports whether a post or a comment, in any forum, has
# id. Tags key on a bare id that cannot tell a post from a comment, so an id
# either table holds is never free for a new row of either.
def identifier_held(id):
    return mochi.db.exists("select 1 from posts where id=? union all select 1 from comments where id=?", id, id)

# identifier_foreign(id, table, forum_id) reports whether id names a row the
# forum's own fan-out or dump may not write as a row of table ("posts" or
# "comments"): a row of the other table, in any forum, or one of table in
# another forum. Each row an owner sends is bound to that owner's forum.
def identifier_foreign(id, table, forum_id):
    other = "comments" if table == "posts" else "posts"
    if mochi.db.exists("select 1 from " + other + " where id=?", id):
        return True
    return mochi.db.exists("select 1 from " + table + " where id=? and forum!=?", id, forum_id)

# identifier(given) -> the id a post or comment the user writes takes: the one
# their client chose, so a create sent again after its answer was lost finds
# what the first made, when it is in the shape this server mints; else a new
# one.
def identifier(given):
    if given and mochi.text.valid(given, "id"):
        return given
    return mochi.uid()

# creating_start(id) -> whether this call may make the create under id, which
# it then holds against a resend: core's claim (mochi.lock), tested and taken
# in one step and let go of when the call ends, however it ends. A resend
# whose first is still working is told to wait rather than answered before
# the first knows its outcome, or doing its work twice. False while another
# call holds it.
def creating_start(id):
    return mochi.lock.claim("creating/" + id)

# creating_race(id, point) ends the call where a test has a create under id
# die at point ("files", once its files are saved; "row", once its row is
# written), once for each id: "races/create" on a development server.
def creating_race(id, point):
    if development("races/create", "") != point or mochi.cache.age("races/create/" + id) != None:
        return
    mochi.cache.write("races/create/" + id, "1")
    development_raise("races/create")

# kept(id, kind) -> the files a create under id that died after saving them
# kept, which a resend takes as its own: a set is saved whole or not at all,
# and a resend under the id sends the same files. Saving them again would
# give the item each twice, and clearing them could take the files of a twin
# sent alongside.
def kept(id, kind="object"):
    return attachment_list(id, kind=kind)

# post_repeat(id, forum, member) -> whether id names a post this member already
# wrote in this forum: a create sent again after its answer was lost.
def post_repeat(id, forum, member):
    return mochi.db.exists("select 1 from posts where id=? and forum=? and member=?", id, forum, member)

# comment_repeat(id, forum, post, member) -> whether id names a comment this
# member already wrote on this post: a create sent again after its answer was
# lost.
def comment_repeat(id, forum, post, member):
    return mochi.db.exists("select 1 from comments where id=? and forum=? and post=? and member=?", id, forum, post, member)

# attachments_land(rows, table, id, forum_id) files the attachment rows a
# forum's event or dump carries for its post (table "posts") or comment
# ("comments"), with the forum as their provenance. Every caller has refused
# an id identifier_foreign names first, so the row with id is that forum's.
def attachments_land(rows, table, id, forum_id):
    if not rows:
        return
    attachment_store(rows, forum_id, id, kind="comment" if table == "comments" else "object")  # attachment-ok: callers take the forum's own event or dump, and refuse an id identifier_foreign names


# Cap free-text moderation input (reasons, report details) so one field can't
# approach the 1MB body limit. Truncates rather than rejecting: a reason/detail is
# explanatory, and an over-long value is almost certainly a paste or abuse.
def cap_text(text, limit=2000):
    return text_cut_plain(text, limit)

# Helper: Does the current user own this forum's entity?
# Source of truth is core/users.db.entities — the private key bearer is the owner.
def owned(forum_id):
    # A community on another network is keyed by its address, which is no
    # entity: nobody here owns it.
    return mochi.text.valid(forum_id, "entity") and len(mochi.entity.get(forum_id)) > 0

# Helper: Build a set of forum IDs the current user owns, for batched checks in list views.
def owned_set():
    return {e["id"]: True for e in mochi.entity.owned() if e.get("class") == "forum"}

# Helper: Check if current user has access (queries remote owner if not local owner)
# Use this for actions that need to work for both owners and delegated moderators
def check_access_remote(a, forum_id, operation):
    user_id = a.user.identity.id if a.user and a.user.identity else None
    return check_access_remote_user(user_id, forum_id, operation)

# check_access_remote for a user named by their identity, or None for an
# anonymous caller: what a helper with no request checks with.
def check_access_remote_user(user_id, forum_id, operation):
    # If we own the forum, check locally
    if owned(forum_id):
        return check_access_user(user_id, forum_id, operation)

    # Query owner for access. A community on another network is keyed by its
    # address, which no owner answers for over P2P: nobody here moderates it.
    if not user_id or not mochi.text.valid(forum_id, "entity"):
        return False

    access_response = mochi.remote.request(forum_id, "forums", "access/check", {
        "operations": [operation],
        "user": user_id,
    })
    return access_response.get(operation, False)

# Helper: Check if current user has access to perform an operation
# Uses hierarchical access levels: post grants comment+vote+view, etc.
# Only owners (with "*" access) have full permissions.
def check_access(a, forum_id, operation):
    user = None
    if a.user and a.user.identity:
        user = a.user.identity.id
    return check_access_user(user, forum_id, operation)

# check_access for a user named by their identity, or None for an anonymous
# caller: what a helper with no request checks with. The owner is recognised by
# this server's user owning the forum, and only for a real authenticated user:
# owned() keys on the thread-local effective user, which for an anonymous
# request to a public action is the entity owner.
def check_access_user(user, forum_id, operation):
    owner = False
    if user:
        owner = owned(forum_id)
    return access_granted(user, forum_id, [operation], owner)[operation]

# access_granted(user, forum_id, operations, owner) -> {operation: bool}: which
# of operations the forum's rules give user, an identity or None for an
# anonymous caller. owner, decided by the caller, holds everything. A level
# ("view" ... "moderate") is held where a level at or above it is; anything
# else ("manage") only by the owner or a holder of the "*" operation. The "*"
# probe comes first: a rule naming the user is authoritative and ends the
# check, a deny giving them nothing and a level capping them at it, so a user
# capped at "view" cannot regain "post" through a wildcard grant. Without one,
# the group and wildcard rules decide, asked from the highest level down, so
# a user holding one level is asked nothing for the levels below it. The one
# access rule check_access_user and check_event_access both apply. named, where
# given, is the forum's rules as access_named reads them, for a caller asking
# about many users at once (roster_reconcile), which reads them once.
def access_granted(user, forum_id, operations, owner, named=None):
    resource = "forum/" + forum_id
    if owner or mochi.access.check(user, resource, "*"):
        return {operation: True for operation in operations}
    if user:
        rule = (named if named != None else access_named(forum_id)).get(user)
        if rule:
            level = rule.get("operation") if rule.get("grant", 1) != 0 else None
            return {operation: level in ACCESS_LEVELS and operation in ACCESS_LEVELS and ACCESS_LEVELS.index(level) >= ACCESS_LEVELS.index(operation) for operation in operations}
    result = {operation: False for operation in operations}
    held = False
    for operation in sorted([o for o in operations if o in ACCESS_LEVELS], key=lambda o: -ACCESS_LEVELS.index(o)):
        # One check.any per level asked: each pays a fixed cost in core
        # (identity lookup, the access database, the group walk).
        held = held or mochi.access.check.any(user, resource, ACCESS_LEVELS[ACCESS_LEVELS.index(operation):])
        result[operation] = held
    return result

# access_named(forum_id) -> {subject: rule}: the forum's rules by the subject
# each names, the first where a subject has several, as access_granted takes
# them. Read from the rules themselves, which raise rather than answer nothing
# when they cannot be read.
def access_named(forum_id):
    named = {}
    for rule in mochi.access.list.resource("forum/" + forum_id) or []:
        subject = rule.get("subject")
        if subject not in named:
            named[subject] = rule
    return named

# access_admitting(named) -> whether any of the forum's rules could let in a
# person it does not name: a group, a role, "+" or "*" granted a level or
# everything.
def access_admitting(named):
    for subject, rule in named.items():
        if type(subject) != "string" or not subject or subject[0] not in "@#+*":
            continue
        if rule.get("grant", 1) != 0 and (rule.get("operation") in ACCESS_LEVELS or rule.get("operation") == "*"):
            return True
    return False

# May this caller view this forum? Access rules are authoritative for a forum
# this host holds. A replica carries no local rules, so membership authorises
# there - and only there, so a stale members row cannot override a revoked
# grant. Never read entity.info's privacy: it is None for a remote entity.
def can_view_forum(a, forum_id, user_id):
    # A community on another network is read through the user's own account,
    # so its rows are theirs alone: the member who holds it may view it.
    if not mochi.text.valid(forum_id, "entity"):
        return bool(user_id) and mochi.db.exists("select 1 from members where forum=? and id=?", forum_id, user_id)
    if check_access(a, forum_id, "view"):
        return True
    if not user_id or mochi.entity.info(forum_id) != None:
        return False
    return mochi.db.exists("select 1 from members where forum=? and id=?", forum_id, user_id)

# check_event_access(user_id, forum_id, operation): whether a person named by
# an event's header may perform operation, under access_granted. The owner is
# recognised as the forum entity's creator.
def check_event_access(user_id, forum_id, operation):
    return event_access(user_id, forum_id, [operation])[operation]

# event_access(user_id, forum_id, operations) is check_event_access for
# several operations at once.
def event_access(user_id, forum_id, operations):
    entity = mochi.entity.info(forum_id)
    return access_granted(user_id, forum_id, operations, bool(user_id) and bool(entity) and entity.get("creator") == user_id)

# Helper: Broadcast event to all members of a forum via the durable
# broadcast log. Sequence + log + gap-detection live in core. Where core
# tells the app of group changes (told), the roster is kept by the rule
# changes and those, and the fan-out only reads it; on an older core it is
# reconciled with the forum's rules first, so the fan-out never outruns them.
def broadcast_event(forum_id, event, data, exclude=None):
    if not forum_id:
        return
    members = roster(forum_id) if told() else roster_reconcile(forum_id)
    mochi.broadcast.send(forum_id, forum_id, members, "forums", event, data, exclude or "")

# roster(forum_id) -> the forum's members, as the fan-out reaches them.
def roster(forum_id):
    return [row["id"] for row in mochi.db.rows("select id from members where forum=?", forum_id) or []]

# told() -> whether core tells the app when a group its rules name gains or
# loses members (hook_group_changed), and raises, rather than answering no,
# when an access check cannot read the rules or the groups. Both come with
# mochi.access.decide.
def told():
    return hasattr(mochi.access, "decide")

# hook_group_changed: core tells the app that groups the user's rules name
# gained or lost members (app.json hooks, group/changed). Each forum this user
# owns whose rules name one has its roster reconciled, so a member a group
# change took view from leaves the fan-out then.
def hook_group_changed(e):
    subjects_reconcile("@", e.detail.get("groups"))

# hook_role_changed: core tells the app that roles the user's rules name
# ("#user", "#administrator") gained or lost members (app.json hooks,
# role/changed), as when an administrator changes a user's role. Each forum
# this user owns whose rules name one has its roster reconciled, so a member
# a role change took view from leaves the fan-out then.
def hook_role_changed(e):
    subjects_reconcile("#", e.detail.get("roles"))

# subjects_reconcile(prefix, names) reconciles the roster of every forum this
# user owns whose rules name one of names as a subject, under prefix ("@" for
# a group, "#" for a role): over all of them where a rule on every forum
# names one.
def subjects_reconcile(prefix, names):
    if type(names) not in ("list", "tuple"):
        return
    forums = {}
    everything = False
    for name in names:
        if type(name) != "string" or not name:
            continue
        for rule in mochi.access.list.subject(prefix + name) or []:
            resource = rule.get("resource") or ""
            parts = resource.split("/")
            if resource == "forum":
                everything = True
            elif len(parts) == 2 and parts[0] == "forum" and parts[1]:
                forums[parts[1]] = True
    if everything:
        for forum_id in owned_set():
            forums[forum_id] = True
    for forum_id in forums:
        roster_reconcile(forum_id, True)

# roster_reconcile(forum_id, everyone=False) drops every member of a forum
# this user owns whose view its rules have taken away, and answers the members
# who remain. The rules bind this server's checks alone: a member reads their
# own server's copy and stays on the fan-out until dropped. A rule change runs
# it over every member (everyone), as a group change does where core tells
# the app of one (hook_group_changed). On an older core every fan-out runs it
# too, so a change the forum is not told of, a group losing a member, holds by
# the next event; there it skips a forum anyone may view, which only a deny,
# itself a rule change, closes to a member.
#
# The forum's creator and rules are read once for the pass, not once a member.
# Where checks raise when a read fails (told), every no was read, and the pass
# drops at once; a failed read ends it before anyone is dropped. On an older
# core a member is dropped at once only where the rules read in the pass
# explain the loss: a rule naming them that does not give view, or no rule
# left that could let in anyone it does not name. Otherwise the answer came
# from core's group and wildcard checks, which answer no as well when a read
# fails there, so the loss is only taken once a pass at least ROSTER_CONFIRM
# seconds after the first still finds it: a failed read does not remove
# anyone, and a member who left a group is dropped by the first fan-out a
# little later.
def roster_reconcile(forum_id, everyone=False):
    members = roster(forum_id)
    if not members or not owned(forum_id):
        return members
    if not everyone and mochi.access.check(None, "forum/" + forum_id, "view"):
        return members
    entity = mochi.entity.info(forum_id)
    creator = entity.get("creator") if entity else None
    named = access_named(forum_id)
    admitting = access_admitting(named)
    certain = told()
    failing = development("roster/unanswered", False)
    doubts = {} if certain else roster_doubts(forum_id)
    doubted = {}
    now = mochi.time.now()
    confirm = development("roster/confirm", ROSTER_CONFIRM)
    gone = []
    for member in members:
        rule = named.get(member)
        if failing and not rule and member != creator:
            # A read that fails raises where checks do.
            if certain:
                development_raise("roster/unanswered")
            granted = False
        else:
            granted = access_granted(member, forum_id, ["view"], member == creator, named)["view"]
        if granted:
            continue
        if certain or rule or not admitting:
            gone.append(member)
            continue
        since = doubts.get(member)
        if type(since) in ("int", "float") and since <= now and now - since >= confirm:
            gone.append(member)
        else:
            doubted[member] = since if type(since) in ("int", "float") and since <= now else now
    if doubted != doubts:
        mochi.cache.write("roster/" + forum_id, json.encode(doubted))
    if not gone:
        return members
    # Off the roster before any is dropped: a drop recounts votes and tells
    # the members, through this, which must find only those who stay.
    for member in gone:
        mochi.db.execute("delete from members where forum=? and id=?", forum_id, member)
    for member in gone:
        member_drop(forum_id, member)
    return [member for member in members if member not in gone]

# How long, in seconds, a member's loss of view that no rule explains is
# watched before it is taken (roster_reconcile).
ROSTER_CONFIRM = 60

# roster_doubts(forum_id) -> {member: since}: the members a forum's roster
# pass found unable to view it with no rule to say why, and since when.
def roster_doubts(forum_id):
    text = mochi.cache.read("roster/" + forum_id)
    doubts = json.decode(str(text), None) if text else None
    return doubts if type(doubts) == "dict" else {}

# Re-derive the cached posts.up / posts.down from the votes log; never patch
# them with counter arithmetic.
def recount_post_votes(post_id):
    if not post_id:
        return
    mochi.db.execute("update posts set up = (select count(*) from votes where post=? and comment='' and vote='up'), down = (select count(*) from votes where post=? and comment='' and vote='down') where id=?", post_id, post_id, post_id)

# Re-derive the cached comments.up / comments.down for a single comment
# from the votes log. Same replication semantics as recount_post_votes.
def recount_comment_votes(comment_id):
    if not comment_id:
        return
    mochi.db.execute("update comments set up = (select count(*) from votes where comment=? and vote='up'), down = (select count(*) from votes where comment=? and vote='down') where id=?", comment_id, comment_id, comment_id)

# Re-derive the cached posts.comments (non-removed comment count) for a
# single post from the comments log. Same replication semantics as
# recount_post_votes: the SELECT subquery re-evaluates on every replica
# during replay.
def recount_post_comments(post_id):
    if not post_id:
        return
    mochi.db.execute("update posts set comments = (select count(*) from comments where post=? and status != 'removed') where id=?", post_id, post_id)

# error_message_timeout: core calls this when a fan-out to a member aged out
# undelivered. Remove them only when the directory shows no host left
# (locations == 0) - definitely gone, not a transient outage or a server
# migration in progress.
def error_message_timeout(e):
    if e.detail.get("locations", 1) != 0:
        return
    member_remove(e.entity)

# error_subscriber_unreachable: core suspended this member - every delivery
# across the whole evict window failed with no contradicting success - and
# asks us to drop them so fan-out stops paying for a dead host. If they
# return, they re-join.
def error_subscriber_unreachable(e):
    member_remove(e.entity)

# member_remove drops every membership a gone member holds and refreshes
# the affected forums' counts.
def member_remove(member):
    affected = mochi.db.rows("select distinct forum from members where id=?", member)
    for _row in mochi.db.rows("select forum, id from members where id=?", member) or []:
        mochi.db.execute("delete from members where forum=? and id=?", _row["forum"], _row["id"])
    for r in affected:
        # Drop the removed member's votes too, aligning with event_unsubscribe_event.
        member_votes_drop(r["forum"], member)
        # Drop them from the broadcast replay roster as well - event_subscribe
        # added them there, and leaving the record keeps a live replica feeding
        # a member we have just removed.
        mochi.broadcast.subscriber.remove(r["forum"], member)
        mochi.db.execute("update forums set members=(select count(*) from members where forum=?), updated=? where id=?", r["forum"], mochi.time.now(), r["forum"])

# member_drop takes one member off a forum this user owns: their votes, the
# roster row, the fan-out and replay entries, the count, and their own host's
# copy - the delete event, sent with a reason, tears down exactly the sender's
# forum there, which is what a removed member must see. Access rules stay the
# caller's.
def member_drop(forum_id, member_id):
    mochi.db.execute("delete from members where forum=? and id=?", forum_id, member_id)
    member_votes_drop(forum_id, member_id)
    # Dropping them from the fan-out list stops new posts but not replay: core
    # keeps a subscription record so a lagging subscriber can resync, and it
    # lives on the log's own clock. Without this a removed member could still
    # pull posts made after they were removed.
    mochi.broadcast.subscriber.remove(forum_id, member_id)
    mochi.db.execute("update forums set members=(select count(*) from members where forum=?), updated=? where id=?", forum_id, mochi.time.now(), forum_id)
    # The reason lets their host show and notify a removal rather than a
    # deletion; a host on an older release ignores it and still purges.
    mochi.message.send({"from": forum_id, "to": member_id, "service": "forums", "event": "forum/delete"}, {"reason": "removed"})

# error_broadcast_gap: core calls this when an unfillable broadcast gap was
# skipped and events were permanently lost. broadcast/resync can't replay a
# pruned gap, so pull a fresh full snapshot.
def error_broadcast_gap(e):
    request_resync(e.entity)


# idle_resync_age: how long without applying any broadcast from a subscribed
# forum before the next view re-subscribes (the owner may have pruned us after a
# long idle). Matches core's broadcast_log_age.
idle_resync_age = 7 * 86400

# The seconds after a pull of a forum in which request_resync starts no other.
RESYNC_THROTTLE = 60

# request_resync pulls a fresh schema dump from the owner when an incoming event
# references data we lack; subscribers only, throttled to once per
# RESYNC_THROTTLE seconds per forum. name, when given, asks for the first part as a subscriber of that
# name, which the owner registers before it reads it. budget is the seconds the
# call may spend on parts after the first, PART_TIME when None (it is defined
# after this). One that cannot
# start now is put off rather than dropped, unless defer is False: a
# subscription still filling asks again by itself (schedule_fill). force, for a
# resync the user asks for, starts it at once whatever is under way.
def request_resync(forum_id, name=None, budget=None, defer=True, force=False):
    """Returns True iff every part of a fresh schema was fetched and applied
    within this call. A pull that runs out of time is continued by
    schedule_schema; one that fails waits for the next resync."""
    row = mochi.db.row("select server, synced from forums where id=?", forum_id)
    if not row:
        return False
    if not row["server"]:
        return False
    now = mochi.time.now()
    # A pull under way, its continuation pending, finishes first: one started
    # beside it would take the forum again from the start. One within the last
    # minute stands. What asked for this one - a gap, an event naming what is
    # not held - may need what they read before it, so it runs after them.
    pending = fill_pending(forum_id, "schedule_schema")
    throttle = development("resync/throttle", RESYNC_THROTTLE)
    if not force and (pending or (row["synced"] and now - row["synced"] < throttle)):
        if defer:
            resync_defer(forum_id, throttle + 1 if pending else throttle + 1 - (now - row["synced"]))
        return False
    mochi.db.execute("update forums set synced=? where id=?", now, forum_id)
    peer = mochi.remote.peer(row["server"])
    # What the replica holds before the first part is read: only those rows may
    # be pruned once the pull completes, so a row written after it began is
    # never one the pull failed to list.
    pull = hold_begin(forum_id)
    held = hold_snapshot(forum_id)
    schema = schema_fetch(forum_id, peer, SCHEMA_START, name)
    if not schema or schema.get("error"):
        hold_end(forum_id, pull)
        return False
    hold_claim(forum_id, pull)
    if not insert_forum_schema(forum_id, schema, peer, now, budget=budget, held=held, pull=pull):
        return False
    schema_completed(forum_id)
    return True

# schema_completed(forum_id): a pull reached the last part, so the replica holds
# the owner's window and its idle timer starts again. A subscription still
# filling is then whole: the page leaves its loading state.
def schema_completed(forum_id):
    mochi.broadcast.touch(forum_id)
    filled = mochi.db.execute("update forums set populated=1 where id=? and populated=0", forum_id) > 0
    fp = forum_fingerprint(forum_id)
    if fp:
        mochi.websocket.write(fp, {"type": "forum/resynced", "forum": forum_id})
        if filled:
            mochi.websocket.write(fp, {"type": "forum/update", "forum": forum_id})

# resync_defer(forum_id, wait) puts off a resync request_resync could not start
# for wait seconds, once a forum however often it is asked for meanwhile.
def resync_defer(forum_id, wait):
    if not fill_pending(forum_id, "schedule_resync"):
        mochi.schedule.after("schedule_resync", {"forum": forum_id}, wait)

# schedule_resync(e): a resync put off (resync_defer), put off again while a
# pull still runs.
def schedule_resync(e):
    if e.source != "schedule":
        return
    forum_id = e.data.get("forum", "")
    if not mochi.text.valid(forum_id, "entity"):
        return
    request_resync(forum_id)

# fill_wait(attempt) -> the seconds before each pull of a subscription still
# filling (schedule_fill): the first past the throttle in which request_resync
# lets no second pull start, each after four times the last (61, 244, 976,
# 3904 and 15616). Past the last, a view of the forum starts them again
# (maybe_fill), so a subscription nobody looks at wakes nothing.
FILL_FACTORS = [1, 4, 16, 64, 256]

def fill_wait(attempt):
    return (development("resync/throttle", RESYNC_THROTTLE) + 1) * FILL_FACTORS[attempt]

# fill_pending(forum_id, event) -> bool: whether a scheduled event of the forum
# is pending.
def fill_pending(forum_id, event):
    for scheduled in mochi.schedule.list():
        if scheduled.event == event and scheduled.data.get("forum") == forum_id:
            return True
    return False

# fill_schedule(forum_id, attempt, name, delay) schedules a subscription's
# pull after fill_wait(attempt), or after delay when one is given, unless one
# is pending or the waits have run out; the pull that follows waits the next
# wait in turn. name, when given, asks as a subscriber.
def fill_schedule(forum_id, attempt=0, name=None, delay=None):
    if attempt >= len(FILL_FACTORS) or fill_pending(forum_id, "schedule_fill"):
        return
    data = {"forum": forum_id, "attempt": attempt if delay != None else attempt + 1}
    if name:
        data["name"] = name
    mochi.schedule.after("schedule_fill", data, fill_wait(attempt) if delay == None else delay)

# schedule_fill(e): a subscription still filling pulls the schema, and asks
# again later until it is whole. A pull already under way - a continuation, or
# a part retried - is left to finish first (request_resync).
def schedule_fill(e):
    if e.source != "schedule":
        return
    forum_id = e.data.get("forum", "")
    if not mochi.text.valid(forum_id, "entity"):
        return
    attempt = number(e.data.get("attempt", 0))
    name = e.data.get("name")
    if type(name) != "string" or not mochi.text.valid(name, "name"):
        name = None
    row = mochi.db.row("select populated from forums where id=?", forum_id)
    if not row or row["populated"] != 0:
        return
    request_resync(forum_id, name, defer=False)
    row = mochi.db.row("select populated from forums where id=?", forum_id)
    if row and row["populated"] == 0:
        fill_schedule(forum_id, attempt, name)

# maybe_fill(a, forum_id): a view of a subscription still filling pulls the
# schema when no pull is waiting.
def maybe_fill(a, forum_id):
    if not a.user:
        return
    row = mochi.db.row("select server, populated from forums where id=?", forum_id)
    if row and row["server"] and row["populated"] == 0:
        fill_schedule(forum_id, 0, a.user.identity.name, 0)

# maybe_resubscribe re-subscribes an idle forum (idle_resync_age), for an owner
# that let the subscriber go, and fills the subscription again from the
# owner's schema, as what was missed is past what the broadcast replays: the
# pull asks as a subscriber, so the owner registers them before it reads.
# touch() stamps the timer so a dead owner is poked once per window.
def maybe_resubscribe(a, forum_id):
    user_id = a.user.identity.id if a.user else None
    if not user_id:
        return
    row = mochi.db.row("select server from forums where id=?", forum_id)
    if not row or not row["server"]:
        return
    if mochi.time.now() - mochi.broadcast.seen(forum_id) <= idle_resync_age:
        return
    registration_send(row["server"],
        {"from": user_id, "to": forum_id, "service": "forums", "event": "subscribe"},
        {"name": a.user.identity.name})
    mochi.broadcast.touch(forum_id)
    mochi.db.execute("update forums set populated=0 where id=?", forum_id)
    fill_schedule(forum_id, 0, a.user.identity.name, 0)

# own_status_interval: how long between status reconciliations of a subscribed
# forum. The owner tells an author what became of their submission as it
# happens; this only catches a copy whose message never arrived.
own_status_interval = 3600

# converge_stale_maximum: how many stale forums the cross-forum landing view
# schedules a reconciliation for per request; the rest converge over the next
# few landings (scheduling stamps `checked`, so a scheduled forum is skipped
# next time).
converge_stale_maximum = 3

# converge_schedule reconciles the user's own posts and comments in a
# subscribed forum against the owner's, which is authoritative for status, after
# answering: the request waits on the owner, for seconds when it is
# unreachable, so it never holds up a page. Throttled per forum on `checked`,
# stamped here, before the request is scheduled, and only by the view that moves
# it, so views arriving before it runs do not schedule it again and an
# unreachable owner is asked once per window. A status it moves reaches an open
# forum or post page over the websocket, as the owner's own report does.
# Answers whether it scheduled one.
#
# Both directions: an optimistic 'pending' that the acceptance never cleared,
# and an 'approved' that the removal never reached. The resync dump cannot do
# this - it is approved-only and bounded, so absence from it proves nothing. The
# owner reports status directly (send_status), so this only catches a report
# that never arrived: one the queue dropped past its age budget while the
# author's server was away.
def converge_schedule(user_id, forum_id):
    if not user_id:
        return False
    row = mochi.db.row("select server, checked from forums where id=?", forum_id)
    if not row or not row["server"]:
        return False
    now = mochi.time.now()
    if row["checked"] and now - row["checked"] < own_status_interval:
        return False
    if not mochi.db.exists("select 1 from posts where forum=? and member=? union all select 1 from comments where forum=? and member=?",
        forum_id, user_id, forum_id, user_id):
        return False
    if mochi.db.execute("update forums set checked=? where id=? and checked=?", now, forum_id, row["checked"]) == 0:
        return False
    mochi.schedule.after("schedule_converge", {"forum": forum_id}, 0)
    return True

def schedule_converge(e):
    if e.source != "schedule":
        return
    user_id = e.user.identity.id if e.user and e.user.identity else None
    forum_id = e.data.get("forum", "")
    if not user_id or not mochi.text.valid(forum_id, "entity"):
        return
    converge_own_status(user_id, forum_id)

# converge_own_status asks the owner about the user's own content in a forum
# held here and applies the answer. Returns True iff a status actually moved.
def converge_own_status(user_id, forum_id):
    if not mochi.db.exists("select 1 from forums where id=? and server!=''", forum_id):
        return False
    posts = mochi.db.rows("select id from posts where forum=? and member=? order by created desc limit 100", forum_id, user_id) or []
    comments = mochi.db.rows("select id from comments where forum=? and member=? order by created desc limit 100", forum_id, user_id) or []
    if not posts and not comments:
        return False
    answer = mochi.remote.request(forum_id, "forums", "status/check", {
        "posts": [p["id"] for p in posts],
        "comments": [c["id"] for c in comments],
    })
    if not answer or answer.get("error"):
        return False
    return apply_own_status(forum_id, user_id, answer) > 0

# converge_stale_status reconciles the forums the cross-forum landing view has
# reason to doubt. That view names no forum, so there is nothing to reconcile
# against; it works from the candidates instead - a post or comment of our own
# that we hold at anything but approved. A row the owner really does hold as
# pending stays a candidate, so the per-forum throttle is what bounds the cost,
# not the candidate list. This gives up the approved-here-but-removed-there
# direction, which the forum and post views still ask about in full. The
# landing itself is not told what moved; it shows it on its next load.
def converge_stale_status(user_id):
    if not user_id:
        return
    rows = mochi.db.rows("""select distinct forum from posts where member=? and status!='approved'
        union select distinct forum from comments where member=? and status!='approved' limit 100""",
        user_id, user_id) or []
    budget = converge_stale_maximum
    for row in rows:
        if budget <= 0:
            break
        if converge_schedule(user_id, row["forum"]):
            budget = budget - 1

# permissions_interval: how long the owner's last answer on what this user may
# do in a subscribed forum is used before it is asked for again, after
# answering. An answer that lets the user moderate is never used: moderate
# decides whether the replica's removed and pending content is shown, and
# nothing tells this server when it is taken away.
permissions_interval = 300

# What forum_permissions answers, and asks the owner for.
PERMISSIONS = ["post", "vote", "comment", "moderate"]

# The owner's last answer on what this user may do in each forum held here:
# one row per forum, with when it was last asked for. checked -1 marks an
# answer something has since changed (permissions_forget), to be asked again.
def permissions_schema_create():
    mochi.db.execute("create table if not exists permissions ( forum text not null primary key, post integer not null default 0, vote integer not null default 0, comment integer not null default 0, moderate integer not null default 0, checked integer not null default 0 )")

# forum_permissions answers what the owner of a forum held here lets the user
# do, as {operation: bool} over PERMISSIONS. Every write still goes to the
# owner, which checks it again, so a kept answer only decides which controls
# show - except moderate, which is why an answer granting it is never kept in
# use (see permissions_interval). Only a replica with a server keeps its answer:
# one with none is never refreshed. Only for a real authenticated caller, who
# keeps their own storage on every route, a hosted domain's included (only an
# action declared "site" moves a signed-in caller onto the route owner's, and
# this app declares none), so the answer kept is theirs; an anonymous request
# runs with the entity owner's storage, as the owner.
def forum_permissions(user_id, forum_id):
    if not mochi.db.exists("select 1 from forums where id=? and server!=''", forum_id):
        return permissions_ask(user_id, forum_id, False)
    row = mochi.db.row("select * from permissions where forum=?", forum_id)
    if row and row["checked"] >= 0 and not row["moderate"]:
        now = mochi.time.now()
        # Stamped first, and only by the view that moves it, so views arriving
        # together schedule one refresh.
        if now - row["checked"] >= permissions_interval and mochi.db.execute("update permissions set checked=? where forum=? and checked=?", now, forum_id, row["checked"]) > 0:
            mochi.schedule.after("schedule_permissions", {"forum": forum_id}, 0)
        return {operation: row[operation] == 1 for operation in PERMISSIONS}
    return permissions_ask(user_id, forum_id, True)

# permissions_ask asks the owner, keeping a complete answer when keep is set. A
# failed or partial one - an error or a transport failure carries none of the
# operations - answers nothing allowed and is not kept, so the next view asks
# again. The answer is written only over the row this ask read: a grant or
# restriction that marked it meanwhile, or an unsubscribe that removed it, wins.
def permissions_ask(user_id, forum_id, keep):
    before = mochi.db.row("select checked from permissions where forum=?", forum_id) if keep else None
    answer = mochi.remote.request(forum_id, "forums", "access/check", {
        "operations": PERMISSIONS,
        "user": user_id,
    })
    if type(answer) != "dict":
        return {}
    for operation in PERMISSIONS:
        if operation not in answer:
            return {}
    result = {operation: answer[operation] == True for operation in PERMISSIONS}
    if keep:
        post = 1 if result["post"] else 0
        vote = 1 if result["vote"] else 0
        comment = 1 if result["comment"] else 0
        moderate = 1 if result["moderate"] else 0
        if before:
            mochi.db.execute("update permissions set post=?, vote=?, comment=?, moderate=?, checked=? where forum=? and checked=?",
                post, vote, comment, moderate, mochi.time.now(), forum_id, before["checked"])
        else:
            mochi.db.execute("insert or ignore into permissions ( forum, post, vote, comment, moderate, checked ) select ?, ?, ?, ?, ?, ? where exists ( select 1 from forums where id=? and server!='' )",
                forum_id, post, vote, comment, moderate, mochi.time.now(), forum_id)
    return result

# permissions_forget marks the kept answer for a forum held here as changed, so
# the next view asks the owner again and a request already on its way cannot
# write the old answer back.
def permissions_forget(forum_id):
    mochi.db.execute("replace into permissions ( forum, checked ) select ?, -1 where exists ( select 1 from forums where id=? )", forum_id, forum_id)

def schedule_permissions(e):
    if e.source != "schedule":
        return
    user_id = e.user.identity.id if e.user and e.user.identity else None
    forum_id = e.data.get("forum", "")
    if not user_id or not mochi.text.valid(forum_id, "entity"):
        return
    if not mochi.db.exists("select 1 from forums where id=? and server!=''", forum_id):
        return
    permissions_ask(user_id, forum_id, True)

# apply_own_status writes the owner's answer over our own rows only. Scoped to
# the forum and to the author so a reply naming someone else's row, or a row of
# another forum we subscribe to, cannot move it.
def apply_own_status(forum_id, user_id, answer):
    moved = 0
    approved = False
    for id, status in (answer.get("posts") or {}).items():
        if not mochi.text.valid(id, "id"):
            continue
        if status not in ("approved", "pending", "removed"):
            continue
        row = mochi.db.row("select id, status from posts where id=? and forum=? and member=? and status!=?", id, forum_id, user_id, status)
        if row:
            post_status_set(forum_id, row, status)
            approved = approved or status == "approved"
            moved = moved + 1
    for id, status in (answer.get("comments") or {}).items():
        if not mochi.text.valid(id, "id"):
            continue
        if status not in ("approved", "pending", "removed"):
            continue
        row = mochi.db.row("select id, post, status from comments where id=? and forum=? and member=? and status!=?", id, forum_id, user_id, status)
        if row:
            comment_status_set(forum_id, row, status)
            approved = approved or status == "approved"
            moved = moved + 1
    # A row of the user's own approved here before the post/create or status
    # message that would cancel: a pull under way must not prune it.
    if approved:
        hold_cancel(forum_id)
    return moved

# Helper: Send a rejection back to the original sender of a submit event.
# Reason is a stable code string (e.g. "access_denied"). The receiver translates
# it via Lingui on the web. Detail is an optional message-bearing detail (e.g.
# the rate-limit window for "rate_limited"); kept short.
# A remote server's attachment rows carry url / thumbnail_url / preview_url
# built for its own routes. The client must never fetch an authenticated
# resource at a path another server chose, so they are dropped from
# every attachments list in a remote answer; the client builds the URL from
# the id and this app's own route, with ?server= for the proxy. That address
# is only as safe as the id in it, so an attachment whose id is not one, and a
# comment's anchor naming no attachment id, go too: a path in either sends the
# request, with the session, to another action of any app.
def strip_remote_urls(value):
    # A remote answer's arrays arrive as tuples (immutable), so this rebuilds
    # rather than mutating in place - popping from a tuple is not possible, and
    # it was the reason an earlier in-place version left every url untouched.
    kind = type(value)
    if kind == "dict":
        result = {}
        for key in value:
            item = value[key]
            if key == "attachments" and type(item) in ("list", "tuple"):
                cleaned = []
                for attachment in item:
                    # Anything but a row with an id is no attachment.
                    if type(attachment) != "dict" or not attachment_identifier(attachment.get("id")):
                        continue
                    cleaned.append({field: attachment[field] for field in attachment if field not in ("url", "thumbnail_url", "preview_url")})
                result[key] = cleaned
            elif key == "attachment" and type(item) == "string":
                result[key] = item if attachment_identifier(item) else ""
            else:
                result[key] = strip_remote_urls(item)
        return result
    if kind in ("list", "tuple"):
        return [strip_remote_urls(item) for item in value]
    return value

# The fields of a remote forum's rows that every client puts into request
# paths, routes and image addresses: ids this app mints, and the people a row
# names. The forum's own id and fingerprint are not taken from the answer at
# all; remote_clean writes the forum that was asked about.
REMOTE_IDS = ("id", "post", "parent")
REMOTE_AUTHORS = ("member", "user", "moderator", "author", "reporter", "resolver")

# remote_valid(row) -> whether a row a remote forum sent holds only ids and
# people that are what this app stores there. An absent or empty field passes;
# a present one must be the shape, so another server cannot aim a reader's
# client at an action of its choosing by naming a post "../delete".
def remote_valid(row):
    for key in REMOTE_IDS:
        value = row.get(key)
        if value == None or value == "":
            continue
        if type(value) != "string" or not mochi.text.valid(value, "id"):
            return False
    for key in REMOTE_AUTHORS:
        value = row.get(key)
        if value == None or value == "":
            continue
        if type(value) != "string" or not mochi.text.valid(value, "author"):
            return False
    target = row.get("target")
    if target != None and target != "":
        if type(target) != "string" or not (mochi.text.valid(target, "id") or mochi.text.valid(target, "author")):
            return False
    return True

# remote_clean(value, forum) -> value: a remote forum's answer about forum,
# with every row remote_valid refuses dropped, and each forum id and
# fingerprint it states replaced by forum's own. In a list whose rows are
# keyed by id, a row without one, and each repeat of one, is dropped as well:
# clients key such a list by id, and a repeated key closes the Android one.
def remote_clean(value, forum):
    kind = type(value)
    if kind == "dict":
        result = {}
        for key in value:
            item = value[key]
            if key == "forum":
                if type(item) == "dict":
                    item = remote_clean(item, forum)
                    item["id"] = forum
                    item["fingerprint"] = forum_fingerprint(forum)
                    result[key] = item
                else:
                    result[key] = forum
            elif key == "fingerprint":
                result[key] = forum_fingerprint(forum)
            else:
                result[key] = remote_clean(item, forum)
        return result
    if kind in ("list", "tuple"):
        rows = [item for item in value if type(item) != "dict" or remote_valid(item)]
        keyed = [row for row in rows if type(row) == "dict" and row.get("id")]
        if keyed:
            seen = {}
            kept = []
            for row in rows:
                if type(row) == "dict":
                    key = row.get("id")
                    if not key or key in seen:
                        continue
                    seen[key] = True
                kept.append(row)
            rows = kept
        return [remote_clean(item, forum) for item in rows]
    return value

# remote_forum(asked, answer) -> the id of the forum a remote answer is about:
# the entity asked for, or, where it was asked for by fingerprint, the id the
# answer names when that id has the fingerprint asked for. None otherwise.
def remote_forum(asked, answer):
    if type(asked) != "string":
        return None
    if mochi.text.valid(asked, "entity"):
        return asked
    claimed = answer.get("id") if type(answer) == "dict" else None
    if mochi.text.valid(asked, "fingerprint") and type(claimed) == "string" and mochi.text.valid(claimed, "entity") and forum_fingerprint(claimed) == asked:
        return claimed
    return None

# The most bytes a name may hold: the "name" pattern's thousand characters, of
# four bytes at most.
NAME_BYTES = 4000

# name_strip(name) -> a peer's name without the controls that embed, override
# or isolate a direction (U+202A to U+202E, U+2066 to U+2069): one of them
# reorders the text around the name for every reader. Joiners and marks, which
# names in many scripts and emoji need, are kept, which is why the name is not
# refused as the "display" pattern would. Anything but a string, and a string
# longer than any name may be, is returned as it is, for the check after it to
# refuse: any peer may send one, and the walk is a step per character.
def name_strip(name):
    if type(name) != "string" or len(name) > NAME_BYTES:
        return name
    kept = []
    for character in name.codepoints():
        code = ord(character)
        if (code >= 0x202A and code <= 0x202E) or (code >= 0x2066 and code <= 0x2069):
            continue
        kept.append(character)
    return "".join(kept)

def send_reject(forum_id, sender_id, kind, target_id, reason, detail=""):
    if not forum_id or not sender_id or not target_id:
        return
    mochi.message.send(
        {"from": forum_id, "to": sender_id, "service": "forums", "event": kind + "/reject"},
        {"id": target_id, "reason": reason, "detail": detail}
    )

# A subscriber applies an edit or delete to its replica optimistically, before
# the owner rules on it (the "optimistic UI" branches of action_post_edit /
# action_post_delete and their comment twins). When the owner refuses, re-push
# the canonical row to just that sender so their replica converges back to the
# truth: their event_post_edit_event overwrites a bad edit in place, and asks
# for a full resync when it finds the row gone (an optimistic delete). No effect
# when the owner no longer holds the row.
def send_post_correction(forum_id, sender_id, post_id):
    if not forum_id or not sender_id:
        return
    post = mochi.db.row("select id, title, body, edited from posts where forum=? and id=?", forum_id, post_id)
    if not post:
        return
    mochi.message.send(
        {"from": forum_id, "to": sender_id, "service": "forums", "event": "post/edit"},
        {"id": post_id, "title": post["title"], "body": post["body"],
         "edited": post.get("edited", 0), "attachments": attachment_list(post_id, forum_id)}
    )

def send_comment_correction(forum_id, sender_id, comment_id):
    if not forum_id or not sender_id:
        return
    comment = mochi.db.row("select id, body, edited from comments where forum=? and id=?", forum_id, comment_id)
    if not comment:
        return
    mochi.message.send(
        {"from": forum_id, "to": sender_id, "service": "forums", "event": "comment/edit"},
        {"id": comment_id, "body": comment["body"], "edited": comment.get("edited", 0),
         "attachments": attachments_wire(comment_id, kind="comment")}
    )

# Tell the author what became of their submission, which their copy holds as
# 'pending'. Addressed directly so it depends on neither membership nor the
# fan-out - a resync applies the owner's dump with insert or ignore and would
# never clear it.
def send_status(forum_id, author_id, kind, target_id, status):
    # Only a Mochi identity holds a copy to converge; an author on another
    # network learns of a moderator's decision through the community.
    if not forum_id or not mochi.text.valid(author_id or "", "entity") or not target_id:
        return
    # The forum's owner holds its rows themselves, no copy to converge: sent
    # them, it would run the replica's handler over the forum's own rows.
    if author_id == forum_owner(forum_id):
        return
    mochi.message.send(
        {"from": forum_id, "to": author_id, "service": "forums", "event": kind + "/status"},
        {"id": target_id, "status": status}
    )

# Helper: notify forum subscribers over WebSocket, keyed on the fingerprint the
# frontend connects with.
def broadcast_websocket(forum_id, data):
    if not forum_id:
        return
    fingerprint = forum_fingerprint(forum_id)
    if not fingerprint:
        return
    mochi.websocket.write(fingerprint, data)

def on_db_commit(table, kind, row_uid):
    if not row_uid:
        return
    
    msg = None
    forum_id = None
    
    if table == "posts" and kind in ("insert", "update"):
        row = mochi.db.row("select forum, member from posts where id=?", row_uid)
        if not row:
            return
        forum_id = row["forum"]
        msg_type = "post/create" if kind == "insert" else "post/edit"
        msg = {"type": msg_type, "forum": forum_id, "post": row_uid, "sender": row.get("member", "")}
        
    elif table == "comments" and kind in ("insert", "update"):
        row = mochi.db.row("select forum, post, member from comments where id=?", row_uid)
        if not row:
            return
        forum_id = row["forum"]
        msg_type = "comment/create" if kind == "insert" else "comment/edit"
        msg = {"type": msg_type, "forum": forum_id, "post": row["post"], "comment": row_uid, "sender": row.get("member", "")}
        
    elif table == "tags" and kind == "insert":
        tag = mochi.db.row("select object, label, source from tags where id=?", row_uid)
        if not tag:
            return
        post = mochi.db.row("select forum from posts where id=?", tag["object"])
        if not post:
            return
        forum_id = post["forum"]
        msg = {
            "type": "tag/add",
            "forum": forum_id,
            "post": tag["object"],
            "tag": {"id": row_uid, "label": tag["label"], "source": tag["source"]}
        }
        
    if not msg or not forum_id:
        return

    fingerprint = forum_fingerprint(forum_id)
    if fingerprint:
        mochi.websocket.write(fingerprint, msg)


def restriction_target(value):
    """Whether a restriction may name this person: a Mochi identity, or the
    actor address a person from another network is a member by."""
    return mochi.text.valid(value, "entity") or remote_ok(value)

# Helper: Check if user is restricted from a forum
# Returns a stable reason code ("banned" / "muted") if restricted, None if
# allowed. Callers localise the code: HTTP via a.error.label, P2P by passing it
# as the reject reason for the requesting side to resolve in its own language.
def check_restriction(forum_id, user_id, operation):
    restriction = mochi.db.row(
        "select * from restrictions where forum=? and user=? and (expires is null or expires > ?)",
        forum_id, user_id, mochi.time.now())

    if not restriction:
        return None

    if restriction["type"] == "banned":
        return "banned"

    if restriction["type"] == "muted" and operation in ["post", "comment"]:
        return "muted"

    # Shadowban returns None but content will be auto-removed
    return None

# write_refusal(forum, sender, operation) -> why a member may not write in a
# forum we own at operation ("post" or "comment"), as a reject reason, or
# None: no access at that level, or a ban or mute. A new item and an edit of
# an old one are held to it alike, so a member muted, banned or put below the
# level cannot go on publishing through their old rows.
def write_refusal(forum, sender, operation):
    if not check_event_access(sender, forum["id"], operation):
        return "access_denied"
    if check_restriction(forum["id"], sender, operation):
        return "restricted"
    return None

# Helper: Check if user is shadowbanned
def is_shadowbanned(forum_id, user_id):
    return mochi.db.exists(
        "select 1 from restrictions where forum=? and user=? and type='shadowban' and (expires is null or expires > ?)",
        forum_id, user_id, mochi.time.now())

# Helper: Log a moderation action for audit trail
def log_moderation(forum_id, moderator_id, action, target_type, target_id, author_id, reason):
    mochi.db.execute(
        "insert into moderation (id, forum, moderator, action, type, target, author, reason, created) values (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        mochi.uid(), forum_id, moderator_id, action, target_type, target_id, author_id, reason, mochi.time.now())

# Helper: Check if user's content requires pre-moderation
def requires_premoderation(forum, user_id, kind):
    # Check content-specific pre-moderation setting
    if kind == "post" and forum.get("moderation_posts"):
        return True
    if kind == "comment" and forum.get("moderation_comments"):
        return True

    # Check new user pre-moderation
    if not forum.get("moderation_new"):
        return False

    # If new_user_days is 0, require first approved content
    if forum.get("new_user_days", 0) == 0:
        approved = mochi.db.exists(
            "select 1 from posts where forum=? and member=? and status='approved' union select 1 from comments where forum=? and member=? and status='approved'",
            forum["id"], user_id, forum["id"], user_id)
        return not approved

    # Check membership age
    member = mochi.db.row("select subscribed from members where forum=? and id=?", forum["id"], user_id)
    if not member:
        return True
    days = (mochi.time.now() - member["subscribed"]) / 86400
    return days < forum.get("new_user_days", 0)

# status_initial(forum, author, kind, moderator) -> the status a new post or
# comment (kind) by author starts at in a forum we own: removed for a
# shadowbanned author, whose copy is never told; pending where the forum holds
# the kind or new members for review, unless the author moderates it; approved
# otherwise. moderator is the caller's own check of the author's moderate
# access. Every path that lands an item asks it - the owner's own, a member's
# submission, the help app's, the network's - so none holds a moderator's own
# item for review.
def status_initial(forum, author, kind, moderator):
    if is_shadowbanned(forum["id"], author):
        return "removed"
    if not moderator and requires_premoderation(forum, author, kind):
        return "pending"
    return "approved"

# An item lands removed only where status_initial found its author
# shadowbanned: hidden marks it so, for status_seen.
def status_hidden(status):
    return 1 if status == "removed" else 0

# status_seen(row) -> the status an item's author is shown of it, as the forum
# that holds it answers them: pending for one their shadowban hid, which their
# own copy has shown since they wrote it; else its status. Every answer that
# names the author's own item's status to them - the status check, a
# re-delivered submit, a remote view - goes through it.
def status_seen(row):
    if row.get("status") == "removed" and row.get("hidden"):
        return "pending"
    return row.get("status")

# The rows of a forum a reader who does not moderate it is shown: approved
# ones, and their own as status_seen gives them pending. The reader's id is
# its one argument.
SEEN = "(status='approved' or (member=? and (status='pending' or (status='removed' and hidden=1))))"

# seen_row(row) -> a row of the forum as a reader who does not moderate it is
# given it: their own hidden item as pending, and no word of the mark.
def seen_row(row):
    row = dict(row)
    row["status"] = status_seen(row)
    row.pop("hidden", None)
    # Nor a record a member's submit only claims (group_claim).
    if row.pop("claim", ""):
        row["remote"] = ""
    return row

# reader_row(row, moderator) -> a post or comment row as any reader of the
# forum is answered it, here or over P2P alike: a reader who does not moderate
# gets seen_row's; a moderator keeps the hidden mark, but never a record a
# member's submit only claims, which nothing has confirmed.
def reader_row(row, moderator):
    if not moderator:
        return seen_row(row)
    row = dict(row)
    if row.pop("claim", ""):
        row["remote"] = ""
    return row

# Helper: Check rate limit for posting/commenting
# Returns True if rate limited, None if allowed. Callers localise the outcome:
# HTTP via a.error.label, P2P via the reject reason resolved by the requester.
def check_rate_limit(forum, user_id, kind):
    if kind == "post":
        limit = forum.get("post_limit", 0)
    elif kind == "comment":
        limit = forum.get("comment_limit", 0)
    else:
        return None

    if limit == 0:
        return None

    window = forum.get("limit_window", 3600)
    since = mochi.time.now() - window

    if kind == "post":
        row = mochi.db.row(
            "select count(*) as count from posts where forum=? and member=? and created > ?",
            forum["id"], user_id, since)
    else:
        row = mochi.db.row(
            "select count(*) as count from comments where forum=? and member=? and created > ?",
            forum["id"], user_id, since)

    count = row["count"] if row else 0
    if count >= limit:
        return True

    return None

# Helper: Send moderation notification to a user
def notify_moderation_action(forum_id, user_id, action, target_type, reason, target_id=""):
    if not user_id or not action:
        return

    # Converge the author's own copy on the new status. Restrict and unrestrict
    # act on a user rather than on a row that carries a status, so there is
    # nothing to converge for those.
    if target_id and target_type in ("post", "comment"):
        if action == "remove":
            send_status(forum_id, user_id, target_type, target_id, "removed")
        elif action == "approve":
            send_status(forum_id, user_id, target_type, target_id, "approved")

    # The author is usually remote: send the action code and let their side
    # render it in their own language, not the moderator's. The local branch is
    # an author who owns the forum.
    entity = mochi.entity.info(forum_id)
    owner_id = entity.get("creator", "") if entity else ""
    if user_id == owner_id:
        notify_moderation_local(forum_id, action, target_type, reason, target_id or user_id)
        return

    # Only a Mochi identity can be reached over P2P; an author on another
    # network is told through the network, when a later phase carries it.
    if not mochi.text.valid(user_id, "entity"):
        return
    mochi.message.send(
        {"from": forum_id, "to": user_id, "service": "forums", "event": "member/notify"},
        {"action": action, "type": target_type, "reason": reason, "source": target_id or user_id}
    )

# Helper: raise the local notification for a moderation action taken on our own
# content. Shared by the forum owner's path and by event_member_notify, so both
# resolve the labels in the reader's own language.
def notify_moderation_local(forum_id, action, target_type, reason, source_id):
    forum = get_forum(forum_id)
    forum_name = forum["name"] if forum else mochi.app.label("moderation.forum_unknown")

    # A reason is a report's code, shown in the reader's language, or a
    # moderator's own words; the sentence carrying it is a label of its own,
    # so each language orders and punctuates it.
    if action == "remove":
        title = mochi.app.label("moderation.removed.title", forum=forum_name)
        if reason:
            body = mochi.app.label("moderation.removed.body." + target_type + ".reason", reason=reason_label(reason))
        else:
            body = mochi.app.label("moderation.removed.body." + target_type)
    elif action == "approve":
        title = mochi.app.label("moderation.approved.title", forum=forum_name)
        body = mochi.app.label("moderation.approved.body." + target_type)
    elif action == "restrict":
        title = mochi.app.label("moderation.restricted.title", forum=forum_name)
        if reason:
            body = mochi.app.label("moderation.restricted.body.reason", reason=reason_label(reason))
        else:
            body = mochi.app.label("moderation.restricted.body")
    elif action == "unrestrict":
        title = mochi.app.label("moderation.unrestricted.title", forum=forum_name)
        body = mochi.app.label("moderation.unrestricted.body")
    elif action == "report":
        # A report we made was settled; the reason carries the outcome.
        if reason not in ("removed", "ignored"):
            return
        title = mochi.app.label("moderation.resolved.title", forum=forum_name)
        body = mochi.app.label("moderation.resolved.body." + reason + "." + target_type)
    else:
        return

    # One topic per kind of action, so muting restrictions in the notification
    # settings does not also silence approvals and removals.
    topic = {"remove": "moderation/removed", "approve": "moderation/approved",
             "restrict": "moderation/restricted", "unrestrict": "moderation/unrestricted",
             "report": "report/resolved"}[action]
    # event_id derived from the moderation target so the same action on the
    # same row dedupes across replicas. source_id is the post/comment/user id.
    event_id = topic + ":" + forum_id + ":" + action + ":" + target_type + ":" + source_id
    notify(topic, forum_id, title, body, "/forums/" + forum_id, event_id=event_id)

# A forum tells us a moderator acted on our own post, comment or membership.
# Accepted only for a forum we hold locally, on the same reasoning as
# event_moderator_notify: core authenticates "from" to an entity the sender
# owns, so this drops notices forged from a stranger's own forum.
def event_member_notify(e):
    forum_id = e.header("from")
    if not mochi.text.valid(forum_id, "entity"):
        return
    if not get_forum(forum_id):
        return
    # Constrain the peer's fields before they reach notify_moderation_local:
    # `action` selects the branch, `type` is concatenated into a label key, and
    # `reason`/`source` are concatenated into the body and the dedup id. A
    # non-string or arbitrary value would build a junk label key or abort the
    # handler mid-concatenation, so pin each to what the owner path can send.
    action = e.content("action")
    if action not in ("remove", "approve", "restrict", "unrestrict", "report"):
        return
    target_type = e.content("type")
    if target_type not in ("post", "comment"):
        target_type = "post"
    reason = e.content("reason")
    if type(reason) != "string":
        reason = ""
    reason = text_cut_plain(reason, 200)
    source = e.content("source")
    if not mochi.text.valid(source, "id"):
        source = forum_id
    notify_moderation_local(forum_id, action, target_type, reason, source)

# How many access notices forums not held here may raise for the user in an
# hour, whichever servers they are on: a server mints forums, grants in them
# and its peer id at will, so a count kept by any of them could be started
# again by sending under a new one.
ACCESS_GRANTED_LIMIT = 10

# How many access notices one forum held here may relay in an hour
# (event_access_relayed), apart from the count strangers share.
ACCESS_RELAYED_LIMIT = 10

# access_granted_limit(relay) -> the hourly ceiling of the notices relay told,
# '' for those forums told for themselves.
def access_granted_limit(relay):
    if relay:
        return development("grants/relayed", ACCESS_RELAYED_LIMIT)
    return development("grants/limit", ACCESS_GRANTED_LIMIT)

# access_granted_counted(relay) -> whether another notice that is only its
# sender's word may be raised, counting it: at most ACCESS_GRANTED_LIMIT in
# any hour from forums telling for themselves, and ACCESS_RELAYED_LIMIT through
# each forum held here that relays. The count is kept in the user's own database
# (notices), where it lasts, and the count and its new row are one
# transaction, so notices arriving together cannot both take the last place.
def access_granted_counted(relay=""):
    now = mochi.time.now()
    tx = mochi.db.transaction()
    tx.execute("delete from notices where created<=?", now - 3600)
    held = tx.row("select count(*) as count from notices where relay=?", relay)
    if held and held["count"] >= access_granted_limit(relay):
        tx.commit()
        return False
    tx.execute("insert into notices (created, relay) values (?, ?)", now, relay)
    tx.commit()
    return True

# A forum's owner tells us they gave us access to it. Unsolicited, like a
# friend invitation, since an invitee holds nothing of the forum yet; core
# authenticates "from" to an entity the sender owns, and the level is pinned to
# what access/set grants. For a forum held here the name is the one held. One
# not held is only the sender's word, so the forum is asked: it must answer
# that it is a forum this user may view, under its name, and that it grants
# them the level; and forums not held here raise ACCESS_GRANTED_LIMIT such
# notices an hour at most, from all servers together. The link opens the
# forum through its owner's server when we do not hold it, which is where the
# web offers to subscribe.
def event_access_granted(e):
    access_granted_tell(e, e.header("from"), "")

# The same grant told through another forum of its owner's that we hold
# (access_relay): the owner is someone whose forum we are a member of, and
# only their server can send from that forum, so it is told apart from the
# limit strangers share, which one server could otherwise fill to keep every
# other grant untold for the hour; and counted against the forum that relayed
# it, ACCESS_RELAYED_LIMIT an hour, so the owner of one forum cannot raise
# notices without end under names of their choosing. The forum it names is
# asked all the same, held here or not: nothing ties it to the relay's owner.
# Through a forum we do not hold it is dropped; the grant's own event is told
# as any is.
def event_access_relayed(e):
    relay = e.header("from")
    if not get_forum(relay):
        return
    access_granted_tell(e, e.content("forum"), relay)

# access_granted_tell(e, forum_id, relay) raises the notice of a grant in a
# forum. Only a forum held here telling for itself is taken at its word; any
# other notice is counted, towards ACCESS_GRANTED_LIMIT, or, told through a
# forum of its owner's that we hold (relay), towards that forum's own
# ACCESS_RELAYED_LIMIT, and the forum it names is asked.
def access_granted_tell(e, forum_id, relay):
    related = bool(relay)
    if type(forum_id) != "string" or not mochi.text.valid(forum_id, "entity"):
        return
    level = e.content("level")
    if level not in ACCESS_LEVELS:
        return

    forum = get_forum(forum_id)
    # The user's own forum gives them every level already: a notice naming it
    # is never news, and asked here it would confirm whatever a relay claims.
    if forum and owned(forum_id):
        return
    if not forum or related:
        # Counted before anything is asked, whatever the answer: the two
        # lookups are requests this server sends, and a sender whose forum
        # refuses the grant, or does not answer, would otherwise have them
        # sent for every notice without end.
        if not access_granted_counted(relay):
            return
        # A grant told through another forum names one this server may not
        # know the place of: it is asked on the server the grant came from.
        # One held here is asked where it is held from, as every other
        # question about it is, so a relay's server cannot answer for a forum
        # of someone else's.
        peer = e.header("peer") if related and not forum and not e.header("local") else ""
        information = mochi.remote.request(forum_id, "forums", "information", {}, peer)
        if type(information) != "dict" or information.get("id") != forum_id or not mochi.text.valid(information.get("name"), "name"):
            return
        answer = mochi.remote.request(forum_id, "forums", "access/check", {"operations": [level]}, peer)
        if type(answer) != "dict" or answer.get(level) != True:
            return

    # The owner now answers differently, so the next view asks again rather
    # than using the answer kept from before the grant.
    permissions_forget(forum_id)

    if forum:
        name = forum["name"]
        url = "/forums/" + (forum_fingerprint(forum_id) or forum_id)
    else:
        name = information["name"]
        if e.header("local"):
            url = "/forums/" + forum_id
        else:
            url = "/forums/" + forum_id + "?server=" + e.header("peer")

    title = mochi.app.label("notifications.title.access", forum=name)
    body = mochi.app.label("notifications.body.access." + level)
    # Each grant its own event: the same level granted again later is news, a
    # retry of one grant is not. A grant from an older server names none.
    grant = e.content("grant")
    event = "access:" + forum_id + ":" + level
    if type(grant) == "string" and mochi.text.valid(grant, "id"):
        event += ":" + grant
    notify("access", forum_id, title, body, url, event_id=event)

# The kinds of queue work a moderator is told of, each with the arguments its
# notification names: who wrote or reported the item, the post a comment is
# on, and a report's reason.
MODERATOR_KINDS = {
    "pending/post": ["author"],
    "pending/comment": ["author", "post"],
    "report/post": ["reporter", "reason"],
    "report/comment": ["reporter", "reason"],
}

# moderator_notice(forum_id, kind, arguments) -> (topic, title, body, url) of
# a moderator's notification of queue work of a kind in MODERATOR_KINDS,
# rendered here, in this server's language, with the forum's name as held
# here: the owner's for their own, each remote moderator's for theirs.
def moderator_notice(forum_id, kind, arguments):
    forum = get_forum(forum_id)
    name = forum["name"] if forum else mochi.app.label("moderation.forum_unknown")
    fingerprint = forum_fingerprint(forum_id) or forum_id
    if kind == "pending/post":
        return ("moderation/queue", mochi.app.label("moderation.pending.title", forum=name),
                mochi.app.label("moderation.pending.body.post", author=arguments["author"]),
                "/forums/" + fingerprint + "/moderation")
    if kind == "pending/comment":
        return ("moderation/queue", mochi.app.label("moderation.pending.title", forum=name),
                mochi.app.label("moderation.pending.body.comment", author=arguments["author"], post=arguments["post"]),
                "/forums/" + fingerprint + "/moderation")
    return ("moderation/report", mochi.app.label("moderation.report.title", forum=name),
            mochi.app.label("moderation.report.body." + kind.split("/")[1], reporter=arguments["reporter"], reason=reason_label(arguments["reason"])),
            "/forums/" + fingerprint + "/moderation?tab=reports")

# reason_label(reason) -> a moderation reason as a reader is shown it: one of
# REPORT_REASONS in the reader's language, anything else - a moderator's own
# words - as written.
def reason_label(reason):
    if reason in REPORT_REASONS:
        return mochi.app.label("moderation.reason." + reason)
    return reason

# Notify every moderator (owner + 'moderate' grantees) of new queue work of a
# kind in MODERATOR_KINDS, except `exclude_user_id` (the actor). The local
# owner is told here; each remote moderator is sent the kind and its arguments
# in a 'moderator/notify' event and renders the notification in their own
# language.
def notify_moderators(forum_id, kind, arguments, exclude_user_id="", source_id=""):
    entity = mochi.entity.info(forum_id)
    if not entity:
        return
    owner_id = entity.get("creator", "")

    # Dedupe via dict (Starlark has no set literal). Owner is implicit
    # moderator; explicit access rules add the rest.
    moderator_ids = {}
    if owner_id:
        moderator_ids[owner_id] = True
    for rule in (mochi.access.list.resource("forum/" + forum_id) or []):
        if rule.get("operation") != "moderate":
            continue
        if rule.get("grant", 1) != 1:
            continue
        subject = rule.get("subject", "")
        # Skip wildcards, role markers, group markers — only specific users
        # can receive a notification. Group expansion is a future enhancement.
        if not subject or subject in ("*", "+") or subject.startswith("@") or subject.startswith("#"):
            continue
        moderator_ids[subject] = True

    if exclude_user_id:
        moderator_ids.pop(exclude_user_id, None)
    if not moderator_ids:
        return

    content = {name: str(arguments.get(name, "") or "") for name in MODERATOR_KINDS[kind]}

    for mid in moderator_ids:
        if mid == owner_id:
            topic, title, body, url = moderator_notice(forum_id, kind, content)
            # Stable event_id derived from the triggering source row (post/
            # comment/report id), so replays from another host dedupe.
            notify(topic, forum_id, title, body, url, event_id=topic + ":" + (source_id or forum_id))
        else:
            message = dict(content)
            message["kind"] = kind
            message["source"] = source_id
            mochi.message.send(
                {"from": forum_id, "to": mid, "service": "forums", "event": "moderator/notify"},
                message
            )

# Receive a moderator notification from a forum we moderate: the kind of queue
# work and its arguments, rendered here in our own language. The forum owner
# addresses us by user ID; the message arrives in our user context, so
# notify() routes to our own notifications app.
def event_moderator_notify(e):
    forum_id = e.header("from")
    if not mochi.text.valid(forum_id, "entity"):
        return
    # Only for a forum we hold locally (moderating requires a subscription).
    # Core authenticates "from" to an entity the sender owns, so this drops
    # notifications forged from a stranger's own forum.
    if not get_forum(forum_id):
        return
    kind = e.content("kind")
    if type(kind) != "string" or kind not in MODERATOR_KINDS:
        return
    # A forged notification from any subscribed-forum owner must not carry a
    # non-string or over-long argument into a label: names and a post
    # title are held to a name, a reason to a short line.
    arguments = {}
    for name in MODERATOR_KINDS[kind]:
        value = e.content(name)
        if type(value) != "string":
            value = ""
        if name == "reason":
            value = text_cut_plain(value, 200)
        elif not mochi.text.valid(value, "name"):
            value = mochi.app.label("notifications.mention.author_unknown") if name in ("author", "reporter") else ""
        arguments[name] = value
    source = e.content("source") or ""
    if not mochi.text.valid(source, "id"):
        source = ""
    topic, title, body, url = moderator_notice(forum_id, kind, arguments)
    notify(topic, forum_id, title, body, url, event_id=topic + ":" + (source or forum_id))

# A person on another network has no Mochi server to stream from: their
# avatar is fetched from where their network keeps it by this server. Everyone
# else's asset comes through the shared relay.
def stream_asset(a, entity_id, service, asset):
    if entity_id and not mochi.text.valid(entity_id, "entity"):
        if asset == "avatar" and hasattr(mochi.account, "picture"):
            person_picture(a, entity_id)
            return None
        # A core from before mochi.account.picture: the browser is sent to the
        # address the person's server names.
        found = mochi.account.resolve(entity_id) if asset == "avatar" else None
        if found and safe_web_link(found.get("avatar", "")):
            a.header("Cache-Control", "private, max-age=300")
            a.redirect(found["avatar"])
            return None
        a.error.label(404, "errors.asset_not_set", asset=asset, log=False)
        return None
    # attachment-ok: a wrapper; this gate checks each stream_asset call for its own gate
    return asset_serve(a, entity_id, service, asset)

# How long a person's avatar fetched from their network is served from the
# cache before it is fetched again.
PERSON_PICTURE_AGE = 86400

# How long a failed fetch of a person's avatar keeps it from being fetched
# again: a copy already held is served meanwhile.
PERSON_PICTURE_FAILED = 3600

def person_picture(a, person):
    """Serve the avatar of a person on another network, which this server
    fetches (mochi.account.picture) and keeps in the cache: a reader's browser
    that loaded it from the person's server would tell that server who read
    the forum and when. A copy older than PERSON_PICTURE_AGE is fetched again,
    and served still where the fetch fails. A fetch that failed is not tried
    again for PERSON_PICTURE_FAILED: the route is public, and each try is a
    lookup and a transfer of up to 4 MB. Only a signed-in caller's failure
    is kept: an anonymous request runs on the owner's storage under core's
    budget for strangers, so a visitor who had spent their share would
    otherwise keep the picture from the owner and every reader for that
    time. The caller has authorised the request."""
    entry = "person/" + mochi.crypto.hash.sha256(person) + "/avatar"
    kind = mochi.cache.read(entry + ".type", maximum=100)
    age = mochi.cache.age(entry + ".type")
    if kind and age != None and age < PERSON_PICTURE_AGE and a.write.cache(entry, str(kind)):
        return
    failed = mochi.cache.age(entry + ".failed")
    if failed == None or failed >= PERSON_PICTURE_FAILED:
        answer = mochi.account.picture(person)
        fetched = person_picture_type(answer)
        if fetched and mochi.cache.write(entry, answer["body"]) != None:
            # The type is kept only once the picture is, so a type found is a
            # picture cached.
            mochi.cache.write(entry + ".type", fetched)
            kind = fetched
        elif a.user:
            mochi.cache.write(entry + ".failed", "")
    if kind and a.write.cache(entry, str(kind)):
        return
    a.error.label(404, "errors.asset_not_set", asset="avatar", log=False)

# person_picture_type(answer) -> string: the type a picture mochi.account.picture
# answered is kept and served as: the type core gives where it names an image
# other than SVG, which covers every raster type core reads, AVIF and HEIF
# among them; else what its bytes are; "" where there is no picture to serve.
def person_picture_type(answer):
    if type(answer) != "dict" or not answer.get("body"):
        return ""
    given = answer.get("type")
    if type(given) == "string" and len(given) <= 100 and given.startswith("image/") and given != "image/svg+xml":
        return given
    sniffed = attachment_sniff(answer["body"])
    if sniffed.startswith("image/") and sniffed != "image/svg+xml":
        return sniffed
    return ""

_PERSON_ASSETS = ("avatar", "banner", "favicon", "style", "information")

# Whether the caller may see this post/comment row, and so its author's asset.
# An approved row is public within the forum; a removed or pending row is served
# only to its own author or a moderator, so the proxy can't confirm the author
# of content the caller isn't allowed to see.
def asset_row_visible(a, forum, row):
    if not forum or not row:
        return False
    if row["status"] == "approved":
        return True
    uid = a.user.identity.id if a.user and a.user.identity else None
    if uid and row["member"] == uid:
        return True
    return moderating(a, forum)

# moderating(a, forum) -> whether the caller may moderate a forum held here,
# and so see its removed and pending rows: on a forum this user owns, its
# rules for the caller (an anonymous one runs here as the owner, and is judged
# as anonymous); on a replica, which holds no rules, the owner's answer for a
# signed-in caller; on a community of another network, nobody. The views that
# show the rows and the proxies that serve their authors' assets ask it alike.
def moderating(a, forum):
    if owned(forum["id"]):
        return check_access(a, forum["id"], "moderate")
    user_id = a.user.identity.id if a.user and a.user.identity else None
    if not user_id or is_community(forum) or not mochi.text.valid(forum["id"], "entity"):
        return False
    return forum_permissions(user_id, forum["id"]).get("moderate", False)

# Proxy a post author's person asset from the people service.
def action_post_asset(a):
    asset = a.input("asset")
    if asset not in _PERSON_ASSETS:
        a.error.label(404, "errors.unknown_asset")
        return
    # Public route - gate on view access first, or knowing a post id confirms
    # that identity posted in a private forum. The route names the forum by id
    # or by fingerprint, as a community on another network is reached.
    forum = get_forum(a.input("forum"))
    forum_id = forum["id"] if forum else a.input("forum")
    if not can_view_forum(a, forum_id, a.user.identity.id if a.user and a.user.identity else None):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return
    # Bind the post to the route forum so this can't resolve a post (and its
    # author) in a forum the URL doesn't name.
    row = mochi.db.row("select member, status from posts where id=? and forum=?", a.input("post"), forum_id)
    if not asset_row_visible(a, forum, row):
        a.error.label(404, "errors.asset_unavailable", asset=asset, log=False)
        return
    return stream_asset(a, row["member"], "people", asset)

# Proxy a moderation participant's person asset. The moderation log and the
# restrictions list name moderators and their targets by id, and neither is a
# post or comment author, so the two proxies above cannot resolve them. Gated on
# moderate rather than view: the log is not public.
def action_moderation_asset(a):
    asset = a.input("asset")
    if asset not in _PERSON_ASSETS:
        a.error.label(404, "errors.unknown_asset")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not check_access_remote(a, forum["id"], "moderate"):
        a.error.label(403, "errors.not_allowed_to_moderate")
        return
    user = a.input("user")
    if not mochi.text.valid(user, "author"):
        a.error.label(404, "errors.unknown_asset")
        return
    # attachment-ok: check_access_remote(moderate) above refuses anyone who cannot moderate the forum
    return stream_asset(a, user, "people", asset)

# Proxy a comment author's person asset from the people service.
def action_comment_asset(a):
    asset = a.input("asset")
    if asset not in _PERSON_ASSETS:
        a.error.label(404, "errors.unknown_asset")
        return
    # Public route - gate on view access first (see action_post_asset).
    forum = get_forum(a.input("forum"))
    forum_id = forum["id"] if forum else a.input("forum")
    if not can_view_forum(a, forum_id, a.user.identity.id if a.user and a.user.identity else None):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return
    # Bind the comment to the route forum.
    row = mochi.db.row("select member, status from comments where id=? and forum=?", a.input("comment"), forum_id)
    if not asset_row_visible(a, forum, row):
        a.error.label(404, "errors.asset_unavailable", asset=asset, log=False)
        return
    return stream_asset(a, row["member"], "people", asset)

VALID_SORTS = ["", "new", "hot", "top", "interests", "ai", "relevant", "active", "scaled", "controversial", "old", "comments"]

# Build the ORDER BY for a post list; `prefix` qualifies columns for the joined
# tag query ("p."). Emit the prefix directly - deriving the joined form with
# .replace() rewrites the "up" inside "updated". Every order ends on the id, so
# posts sharing a second keep one order from page to page; now is the moment a
# scored list began.
def get_post_order(sort, prefix="", now=None):
    if now == None:
        now = mochi.time.now()
    last = prefix + "created desc, " + prefix + "id desc"
    if sort == "top":
        return "(" + prefix + "up - " + prefix + "down) desc, " + last
    if sort == "hot":
        # score / (age_in_hours + 2)
        # We use string formatting because mochi.time.now() is a variable value at runtime
        # Use max(..., 1) to prevent divide by zero if created time is in the future due to clock skew
        return "((" + prefix + "up - " + prefix + "down) + 1) / max((((" + str(now) + " - " + prefix + "created) / 3600) + 2), 1) desc, " + last
    if sort == "active":
        # Hot, by the last activity on the post rather than its creation: a
        # post that is still being voted on or discussed stays up.
        return "((" + prefix + "up - " + prefix + "down) + 1) / max((((" + str(now) + " - " + prefix + "updated) / 3600) + 2), 1) desc, " + last
    if sort == "scaled":
        # Hot, scaled down by how much the post's forum has had in the last
        # month, so a small forum's posts are not buried under a busy one's.
        table = prefix if prefix else "posts."
        return "(((" + prefix + "up - " + prefix + "down) + 1) / max((((" + str(now) + " - " + prefix + "created) / 3600) + 2), 1)) / (1.0 + (select count(*) from posts scale where scale.forum=" + table + "forum and scale.created>" + str(now - 2592000) + ") / 10.0) desc, " + last
    if sort == "controversial":
        # Many votes split both ways: the total weighted by how even the split is.
        return "(case when " + prefix + "up>0 and " + prefix + "down>0 then (" + prefix + "up + " + prefix + "down) * (min(" + prefix + "up, " + prefix + "down) * 1.0 / max(" + prefix + "up, " + prefix + "down)) else 0 end) desc, " + last
    if sort == "old":
        return prefix + "created asc, " + prefix + "id asc"
    if sort == "comments":
        return prefix + "comments desc, " + last
    # Default is "new" (also used as fallback for ai/interests/relevant which do post-query sorting)
    return last

# A list of posts in a time order resumes after the last post it showed, by its
# time and id, since many posts share a second; resuming at the second alone
# skipped the rest of it. A scored order resumes at a position, its scores
# reckoned as they stood when the list began: the last post's time is no place
# in a list sorted by score. Pinned posts all lead the first page and stay out
# of the rest, where a pinned post older than the cursor came back on top.
def page_scored(sort):
    return sort in ("top", "hot", "active", "scaled", "controversial", "comments")

# page_cursor(cursor, before, scored) -> where a list of posts resumes: None for
# its first page, {created, id} for a time order or {position, started} for a
# scored one, or False for a cursor of another shape. A client that predates
# the cursor sends the page's nextCursor as before: a time, or for a scored
# order a position.
def page_cursor(cursor, before, scored):
    if cursor:
        first, _, second = str(cursor).partition(":")
        if not mochi.text.valid(first, "integer"):
            return False
        if scored:
            if not mochi.text.valid(second, "integer"):
                return False
            return {"position": max(int(first), 0), "started": int(second)}
        if not mochi.text.valid(second, "constant"):
            return False
        return {"created": int(first), "id": second}
    if not before or not mochi.text.valid(str(before), "integer"):
        return None
    if scored:
        return {"position": max(int(before), 0), "started": 0}
    return {"created": int(before), "id": ""}

# page_where(cursor, prefix, ascending) -> the condition and its arguments that
# resume a list in time order after the post its cursor names. The bound on
# created alone keeps the walk on the created index: written as one "or", it
# read every row past the cursor.
def page_where(cursor, prefix="", ascending=False):
    if not cursor or "created" not in cursor:
        return "", []
    sign = ">" if ascending else "<"
    if cursor["id"]:
        return " and " + prefix + "created" + sign + "=? and (" + prefix + "created" + sign + "? or " + prefix + "id" + sign + "?)", [cursor["created"], cursor["created"], cursor["id"]]
    return " and " + prefix + "created" + sign + "?", [cursor["created"]]

# page_next(posts, scored, position, started, limit) -> the nextCursor and
# cursor of the page after this one.
def page_next(posts, scored, position, started, limit):
    if scored:
        after = position + limit
        return after, str(after) + ":" + str(started)
    last = posts[-1]
    return last["created"], str(last["created"]) + ":" + last["id"]

# Validate and clean a tag label
def validate_tag(label):
    # A peer's tag may be any type; anything but a string is no label.
    if type(label) != "string" or not label:
        return None
    label = label.strip().lower()
    if not label or len(label) > 50:
        return None
    for ch in label.elems():
        if not (ch.isalpha() or ch.isdigit() or ch == " " or ch == "-" or ch == "/"):
            return None
    return label

# Check if a user can tag a post in a forum
def can_tag_post(user_id, forum, post):
    # Gate the ownership short-circuit on a real user: owned() resolves against the
    # thread-local effective user, which is the entity owner for an anonymous public
    # action. Today's callers (action_tags_add/remove) require auth, but this keeps
    # the helper safe if a public caller is ever added.
    if user_id and owned(forum["id"]):
        return True
    if post.get("member") == user_id:
        return True
    # A replica holds no access rules: the owner answers whether the user
    # moderates the forum. A community on another network has no owner here
    # to ask.
    if not mochi.text.valid(forum["id"], "entity"):
        return False
    return check_access_remote_user(user_id, forum["id"], "moderate")

# tag_permitted(sender, forum, post): whether a member asking the owner to tag
# a post, or to remove one of its tags, may: a moderator, or its author while
# they may still post there, as an edit of it is ruled (write_refusal), so a
# banned, muted or revoked author cannot go on labelling their old posts. Not
# can_tag_post itself, whose owner test keys on this server's user, the
# forum's owner here, whoever sent.
def tag_permitted(sender, forum, post):
    if check_event_access(sender, forum["id"], "moderate"):
        return True
    return post.get("member") == sender and write_refusal(forum, sender, "post") == None

# tags_full(object, moderator) -> whether a post may be given no more tags by
# hand: TAGS_EVENT, all a post/create event may carry, for anyone, and for a
# member who does not moderate, TAGS_SUBMIT given by hand, all a submission
# may. moderator is a function asked only where the answer matters.
def tags_full(object, moderator):
    held = mochi.db.row("select count(*) as count, coalesce(sum(case when source='manual' then 1 else 0 end), 0) as manual from tags where object=?", object)
    if not held:
        return False
    if held["count"] >= TAGS_EVENT:
        return True
    return held["manual"] >= TAGS_SUBMIT and not moderator()

# tag_answer(forum_id, member, event, data) answers a member's tag request
# with the tag as this forum holds it, so a copy the member changed before
# asking returns to it: tag/remove for one refused, tag/add for one kept.
def tag_answer(forum_id, member, event, data):
    if not mochi.text.valid(member, "entity"):
        return
    mochi.message.send({"from": forum_id, "to": member, "service": "forums", "event": event}, data)

# Default AI prompts
AI_PROMPT_TAG = "For each post:\n1. Extract the key entities and topics (up to 10), with canonical English names and relevance scores (0-100). Prefer well-known entities and broad topics that would have their own Wikipedia article (e.g. 'technology', 'sport', 'football') over compound phrases or niche terms. Prefer singular forms (e.g. 'sport' not 'sports'). Include specific names only when they are the central subject.\n2. Assign a novelty score (0-100) where 100 means unique and lower scores mean the post is a near-duplicate of a better version covering the same story.\n\nIf a post is an advertisement, deal, sponsored content, or product promotion, include 'advertising' as an entity with high relevance.\n\nIf the title uses clickbait patterns, include 'clickbait' as an entity with high relevance. Patterns: vague demonstratives ('this', 'these'), withholding ('you won't believe', 'what happened next', 'not what you think'), emotional bait ('will blow your mind', 'will shock you', 'changed my life'), affiliate language ('you need to know', 'we tested', 'we found').\n\nPosts may be prefixed in brackets with any linked domains. When a linked domain corresponds to a well-known company, publication, or institution, include it as an entity with moderate relevance (around 40-60). Do not create a tag from a generic, unrecognised, or link-shortener domain.\n\nReturn JSON only:\n[{\"index\": 0, \"novelty\": 100, \"entities\": [{\"name\": \"Germany\", \"relevance\": 90}]}, ...]\n\nPosts:\n{{posts}}"
AI_PROMPT_SCORE = "Given a user's interests and a list of posts, score each post 0-100 based on relevance to the user.\n\nUser interests: {{interests}}\n\nPosts:\n{{posts}}\n\nReturn JSON only, one score per post in order:\n[{\"index\": 0, \"score\": 85}, ...]"

AI_PROMPT_DEFAULTS = {
    "tag": AI_PROMPT_TAG,
    "score": AI_PROMPT_SCORE,
}

# Get custom AI prompt for a forum entity, or return default
def get_ai_prompt(forum_id, prompt_type):
    col = "ai_prompt_" + prompt_type
    row = mochi.db.row("select " + col + " from forums where id=?", forum_id)
    if row and row.get(col, ""):
        return row[col]
    return AI_PROMPT_DEFAULTS.get(prompt_type, "")

# Parse unified tag response: [{"index": N, "novelty": N, "entities": [{"name": "...", "relevance": N}]}]
def parse_unified_tag_response(text):
    text = text.strip()
    if text.startswith("```"):
        lines = text.split("\n")
        text = "\n".join(lines[1:-1])
    items = json.decode(text, None)
    if not items:
        return []
    result = []
    for item in items:
        idx = item.get("index", 0)
        novelty = item.get("novelty", 100)
        if type(novelty) not in ("int", "float"):
            novelty = 100
        novelty = int(novelty)
        if novelty < 0:
            novelty = 0
        if novelty > 100:
            novelty = 100
        entities = []
        for e in item.get("entities", []):
            name = e.get("name", "")
            relevance = e.get("relevance", 0)
            if not name or type(name) != "string":
                continue
            if type(relevance) not in ("int", "float"):
                continue
            relevance = int(relevance)
            if relevance < 0 or relevance > 100:
                continue
            entities.append({"name": name, "relevance": relevance})
        result.append({"index": idx, "novelty": novelty, "entities": entities[:10]})
    return result

# Resolve AI account: 0 means use default AI account
def resolve_ai_account(ai_account):
    # Account ids are strings now; the stored value may be the legacy integer read
    # back from the integer-affinity column (0 = none), so normalise to a string id.
    ai_account = str(ai_account) if ai_account else ""
    if ai_account:
        return ai_account
    accounts = mochi.account.list("ai")
    if not accounts:
        return ""
    for acc in accounts:
        if "ai" in acc.get("default", "").split(","):
            return acc["id"]
    return accounts[0]["id"]

# Extract http(s) URLs from free text (brackets, parens and quotes treated as
# delimiters so markdown and HTML links are picked up)
def extract_urls(text):
    if not text:
        return []
    cleaned = text
    for ch in ["\n", "\t", "(", ")", "<", ">", '"', "'", "[", "]", ","]:
        cleaned = cleaned.replace(ch, " ")
    urls = []
    for token in cleaned.split(" "):
        if token.startswith("http://") or token.startswith("https://"):
            urls.append(token)
    return urls

# Reduce a URL to its host (scheme, path, credentials, port and leading www.
# stripped), lowercased
def url_domain(url):
    if not url:
        return ""
    if "://" in url:
        url = url[url.index("://") + 3:]
    for sep in ["/", "?", "#"]:
        if sep in url:
            url = url[:url.index(sep)]
    if "@" in url:
        url = url[url.index("@") + 1:]
    if ":" in url:
        url = url[:url.index(":")]
    if url.startswith("www."):
        url = url[4:]
    return url.lower()

# Collect unique domains from a list of URLs, preserving order
def collect_domains(urls):
    domains = []
    seen = {}
    for url in urls:
        domain = url_domain(url)
        if domain and domain not in seen:
            seen[domain] = True
            domains.append(domain)
    return domains

# Tag a post using AI, storing results as AI tags (unified prompt)
def ai_tag_post(forum_id, post_id):
    forum = mochi.db.row("select * from forums where id=?", forum_id)
    if not forum or forum.get("ai_mode", "") == "":
        return
    account = resolve_ai_account(forum.get("ai_account", 0))
    if not account:
        return
    post = mochi.db.row("select id, title, body from posts where id=?", post_id)
    if not post:
        return
    if len(post["body"]) < 20:
        return
    reading = post_reading(post)
    post_text = "0. " + reading
    prompt = get_ai_prompt(forum_id, "tag").replace("{{posts}}", post_text)
    result = mochi.ai.prompt(prompt, account=account)
    if result["status"] != 200:
        return
    items = parse_unified_tag_response(result["text"])
    if not items:
        return
    entry = items[0] if items else None
    if not entry:
        return
    entities = entry.get("entities", [])
    if not entities:
        return
    ai_tag_entities(forum_id, post_id, entities, 0, mochi.crypto.hash.sha256(reading))

# post_reading is what the AI reads of a post to tag it: its title and text,
# after the domains it links to, so the AI can tag recognisable publishers
# (resolved via QID; unrecognised domains drop out).
def post_reading(post):
    body = post["body"]
    title = post.get("title", "")
    text = (title + ": " + body).strip() if title else body
    text = text_cut_plain(text, 500)
    domains = collect_domains(extract_urls(body))
    prefix = ("[links: " + ", ".join(domains) + "] ") if domains else ""
    return prefix + text.replace("\n", " ")

# post_current reports whether a post still reads as it did to its tagging
# pass (digest, of its post_reading). Its time of editing is no sign: two
# edits within a second share it.
def post_current(post_id, digest):
    post = mochi.db.row("select title, body from posts where id=?", post_id)
    return post != None and mochi.crypto.hash.sha256(post_reading(post)) == digest

# ai_tag_again books a post's tagging pass once more, when its text changed
# while it was tagged, unless one already waits: an edit here books its own,
# and one from elsewhere (a federated group's stranger's) does not.
def ai_tag_again(forum_id, post_id):
    for se in mochi.schedule.list():
        if se.event == "schedule_ai_tag" and se.data.get("post") == post_id:
            return
    mochi.schedule.after("schedule_ai_tag", {"forum": forum_id, "post": post_id}, 0)

# How long after Wikidata did not answer a lookup the next one is tried, in
# seconds: as long as its shortest backoff.
WIKIDATA_RETRY = 60

# How long what waits on Wikidata waits for it to answer, in seconds, from the
# first lookup it did not answer. Past that an entity it still does not answer
# is given up as one with no match.
WIKIDATA_PATIENCE = 86400

# How many bytes of entities a step waiting on Wikidata carries: a scheduled
# step's data holds at most 4 KB.
AI_ENTITIES_BYTES = 3000

# ai_tag_entities makes a post's tags of the entities the AI named, each
# resolved to its Wikidata entity (one with none makes no tag). Those Wikidata
# does not answer for wait for a later step (schedule_ai_entities), which does
# not ask the AI again; since is when Wikidata first did not answer for them,
# or 0. None is made once the post's text changed since its pass read it
# (digest): the post is tagged again.
def ai_tag_entities(forum_id, post_id, entities, since, digest):
    patient = not since or mochi.time.now() - since < WIKIDATA_PATIENCE
    kept = []
    found = []
    for item in entities:
        results = mochi.qid.search(item["name"], "en")
        if results == None and patient:
            # Only this one waits: Wikidata may yet answer for the others.
            kept.append(item)
            continue
        if results:
            found.append((item, results[0]["qid"]))
    # The text changed while its entities were looked up: they are of the text
    # before.
    if not post_current(post_id, digest):
        ai_tag_again(forum_id, post_id)
        return
    for item, qid in found:
        # One tag per entity: a post tagged again, or a step left from
        # before, names one already there.
        if mochi.db.exists("select 1 from tags where object=? and qid=?", post_id, qid):
            continue
        label = item["name"].lower()
        tag_id = mochi.uid()
        mochi.db.execute(
            "insert or ignore into tags (id, object, label, qid, relevance, source) values (?, ?, ?, ?, ?, 'ai')",
            tag_id, post_id, label, qid, item["relevance"]
        )
        # The owner's open pages are told as for a tag added by hand; the
        # members by the fan-out.
        mochi.db.commit.fire("tags", "insert", tag_id)
        broadcast_event(forum_id, "tag/add", {"id": tag_id, "object": post_id, "label": label, "qid": qid, "relevance": item["relevance"], "source": "ai"})
    if kept:
        ai_entities_keep(forum_id, post_id, kept, since or mochi.time.now(), digest)

# wikidata_wait is how long a step waiting on Wikidata since a time waits
# before it asks again: as long as Wikidata has been out, from a minute up to
# an hour, so a long outage is not asked about every minute.
def wikidata_wait(since):
    return min(max(WIKIDATA_RETRY, mochi.time.now() - since), 3600)

# ai_entities_keep books the step that makes the tags of a post's entities
# Wikidata did not answer for, once it may have recovered. An entity whose
# name is too long to carry is left out. The size is counted as core stores
# the data, which writes each of < > & as six bytes.
def ai_entities_keep(forum_id, post_id, entities, since, digest):
    kept = []
    size = 0
    for item in entities:
        entry = {"name": item["name"], "relevance": item["relevance"]}
        name = item["name"]
        length = len(json.encode(entry)) + 5 * (name.count("<") + name.count(">") + name.count("&")) + 1
        if size + length > AI_ENTITIES_BYTES:
            continue
        size += length
        kept.append(entry)
    if kept:
        mochi.schedule.after("schedule_ai_entities", {"forum": forum_id, "post": post_id, "entities": kept, "since": since, "digest": digest}, wikidata_wait(since))

# ai_entities_cancel drops the steps waiting to make a post's AI tags, when
# its text changes and it is tagged again: they hold what the AI named in the
# text before.
def ai_entities_cancel(post_id):
    for se in mochi.schedule.list():
        if se.event == "schedule_ai_entities" and se.data.get("post") == post_id:
            mochi.schedule.cancel(se.id)

# Scheduled step making the tags of the entities the AI named for a post that
# Wikidata did not answer for, without asking the AI again.
def schedule_ai_entities(e):
    if e.source != "schedule":
        return
    forum_id = e.data.get("forum", "")
    post_id = e.data.get("post", "")
    entities = e.data.get("entities")
    since = e.data.get("since", 0)
    digest = e.data.get("digest", "")
    # A step's data comes back from JSON: its arrays as tuples, its numbers as
    # floats.
    if not forum_id or not post_id or type(entities) not in ("list", "tuple") or type(since) not in ("int", "float") or type(digest) != "string":
        return
    if not mochi.db.exists("select 1 from posts where id=? and forum=?", post_id, forum_id):
        return
    valid = [{"name": x["name"], "relevance": int(x["relevance"])} for x in entities
             if type(x) == "dict" and type(x.get("name")) == "string" and x.get("name") and type(x.get("relevance")) in ("int", "float")]
    if valid:
        ai_tag_entities(forum_id, post_id, valid, int(since), digest)

# Scheduled event handler for AI tagging
def schedule_ai_tag(e):
    if e.source != "schedule":
        return
    forum_id = e.data.get("forum", "")
    post_id = e.data.get("post", "")
    if forum_id and post_id:
        ai_tag_post(forum_id, post_id)

# Set AI mode and account for a forum
def action_ai_settings(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    user_id = a.user.identity.id
    forum_id = a.input("forum")
    mode = a.input("mode", "")
    account = a.input("account", "")
    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_allowed")
        return
    if mode not in ("", "tag"):
        a.error.label(400, "errors.invalid_ai_mode")
        return
    if account and account != "0":
        accounts = mochi.account.list("ai")
        found = False
        for acc in accounts:
            if acc["id"] == account:
                found = True
                break
        if not found:
            a.error.label(400, "errors.ai_account_not_found")
            return
    mochi.db.execute("update forums set ai_mode=?, ai_account=? where id=?", mode, account, forum["id"])
    return {"data": {"ok": True}}

# Get a forum's AI settings for its owner: the custom prompts and their
# defaults, and the forum's AI mode and account
def action_ai_prompts_get(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum_id = a.input("forum")
    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_allowed")
        return
    prompts = {}
    if forum.get("ai_prompt_tag", ""):
        prompts["tag"] = forum["ai_prompt_tag"]
    if forum.get("ai_prompt_score", ""):
        prompts["score"] = forum["ai_prompt_score"]
    # The mode and account too: the forum row the settings page reads leaves
    # the account out, and a mode change there sends the account it holds.
    # The column's legacy 0 is no account.
    account = forum.get("ai_account", "")
    return {"data": {"prompts": prompts, "defaults": AI_PROMPT_DEFAULTS,
                     "mode": forum.get("ai_mode", ""), "account": str(account) if account else ""}}

# Set custom AI prompts for a forum
def action_ai_prompts_set(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum_id = a.input("forum")
    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_allowed")
        return
    prompt_type = a.input("type")
    # Cap the custom prompt template before it is stored and later fed to
    # mochi.ai.prompt; owner-only, but still no reason to hold an unbounded blob.
    prompt_text = cap_text(a.input("prompt", ""), 10000)
    if prompt_type not in ("tag", "score"):
        a.error.label(400, "errors.invalid_prompt_type")
        return
    col = "ai_prompt_" + prompt_type
    mochi.db.execute("update forums set " + col + "=? where id=?", prompt_text, forum["id"])
    return {"data": {"ok": True}}

# List tags for a post
def action_tags_list(a):
    forum_id = a.input("forum")
    post_id = a.input("post")
    if not post_id:
        a.error.label(400, "errors.missing_post")
        return

    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # View access for forums we host AND replicas; never via
    # mochi.entity.info(), which is None for a remote entity.
    if not can_view_forum(a, forum["id"], a.user.identity.id if a.user and a.user.identity else None):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return

    # Scope the post to the named forum so an arbitrary post id can't be read, and
    # hide a removed or others'-pending post's tags from non-moderators.
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        a.error.label(404, "errors.post_not_found")
        return
    user_id = a.user.identity.id if a.user else None
    if post["status"] != "approved":
        if not (check_access(a, forum["id"], "moderate") or (post["status"] == "pending" and post["member"] == user_id)):
            a.error.label(404, "errors.post_not_found")
            return

    interest_map = get_interest_map(a)
    tags = enrich_tags(mochi.db.rows("select id, label, qid, source, relevance from tags where object=?", post_id) or [], interest_map)
    return {"data": {"tags": tags}}

# Add a tag to a post
def action_tags_add(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    user_id = a.user.identity.id
    forum_id = a.input("forum")
    post_id = a.input("post")
    label = a.input("label")

    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        a.error.label(404, "errors.post_not_found")
        return

    if not can_tag_post(user_id, forum, post):
        a.error.label(403, "errors.not_allowed_to_tag_posts")
        return

    label = validate_tag(label)
    if not label:
        a.error.label(400, "errors.invalid_tag")
        return

    # Deduplicate
    existing = mochi.db.row("select id, label from tags where object=? and label=?", post_id, label)
    if existing:
        return {"data": existing}

    # As many as the owner takes (tags_full), so the tag is not shown here
    # and then answered away. A community on another network keeps its tags
    # here alone, the user's own to give.
    if tags_full(post_id, lambda: owned(forum["id"]) or not mochi.text.valid(forum["id"], "entity") or check_access_remote_user(user_id, forum["id"], "moderate")):
        a.error.label(400, "errors.too_many_tags")
        return

    tag_id = mochi.uid()
    mochi.db.execute("insert into tags (id, object, label) values (?, ?, ?)", tag_id, post_id, label)
    mochi.db.commit.fire("tags", "insert", tag_id)

    # The owner's tag reaches every member. A member's is a request to the
    # owner, as an edit is, kept here meanwhile under the id the owner will
    # store it by; a refusal answers it back. A community on another network
    # keeps its tags here alone.
    if owned(forum["id"]):
        broadcast_event(forum["id"], "tag/add", {"id": tag_id, "object": post_id, "label": label, "source": "manual"})
    elif mochi.text.valid(forum["id"], "entity"):
        mochi.message.send(
            {"from": user_id, "to": forum["id"], "service": "forums", "event": "tag/add/submit"},
            {"id": tag_id, "object": post_id, "label": label}
        )

    # Update user interests from the manually added tag
    update_interests_from_manual_tag(label)

    return {"data": {"id": tag_id, "label": label, "source": "manual"}}

# Remove a tag from a post
def action_tags_remove(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    user_id = a.user.identity.id
    forum_id = a.input("forum")
    post_id = a.input("post")
    tag_id = a.input("tag")

    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        a.error.label(404, "errors.post_not_found")
        return

    if not can_tag_post(user_id, forum, post):
        a.error.label(403, "errors.not_allowed_to_remove_tags")
        return

    if not mochi.text.valid(tag_id, "id"):
        a.error.label(400, "errors.invalid_tag")
        return

    mochi.db.execute("delete from tags where id=? and object=?", tag_id, post_id)
    broadcast_websocket(forum["id"], {"type": "tag/remove", "forum": forum["id"], "post": post_id, "tag": tag_id, "sender": user_id})

    # As for adding: the owner's removal reaches every member, a member's is
    # asked of the owner.
    if owned(forum["id"]):
        broadcast_event(forum["id"], "tag/remove", {"id": tag_id, "object": post_id})
    elif mochi.text.valid(forum["id"], "entity"):
        mochi.message.send(
            {"from": user_id, "to": forum["id"], "service": "forums", "event": "tag/remove/submit"},
            {"id": tag_id, "object": post_id}
        )

    return {"data": {"ok": True}}

# List all tags used in a forum with counts
def action_forum_tags(a):
    forum_id = a.input("forum")
    if not forum_id:
        a.error.label(400, "errors.missing_forum")
        return

    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # A tag list names what a private forum discusses, so it needs the same
    # view gate its posts do. Its siblings on :post/tags already check.
    if not can_view_forum(a, forum["id"], a.user.identity.id if a.user else None):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return

    tags = mochi.db.rows("select label, count(*) as count from tags where object in (select id from posts where forum=?) group by label order by count desc", forum["id"]) or []
    return {"data": {"tags": tags}}

# ACTIONS

# Info endpoint for class context - returns list of forums
def action_information_class(a):
    forums = mochi.db.rows("select * from forums order by updated desc")
    owned_ids = owned_set()

    # Add fingerprints and permissions for owned forums (no P2P calls)
    for f in forums:
        f["fingerprint"] = forum_fingerprint(f["id"])
        if owned_ids.get(f["id"]):
            f["can_manage"] = check_access(a, f["id"], "manage")
            f["can_moderate"] = check_access(a, f["id"], "moderate")
        else:
            # A subscribed forum's row is the OWNER's configuration, held
            # locally only because it replicated. `select *` handed the
            # subscriber the owner's ai prompts, moderation settings and rate
            # limits; the moderation endpoints already strip these.
            strip_forum_config(f)
        destination_set(a, f)
        # For subscribed forums, permissions require P2P - skip here for speed

    settings = mochi.db.row("select sort from settings where id=1") or {"sort": ""}

    return {"data": {"entity": False, "forums": forums, "settings": settings}}

# Info endpoint for entity context - returns forum info with permissions
def action_information_entity(a):
    forum_id = a.input("forum")
    if not forum_id:
        a.error.label(400, "errors.forum_id_required")
        return

    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # a.owner: core answers for the routed entity against the AUTHENTICATED
    # caller. owned() resolved through mochi.entity.get, and an anonymous request
    # to a public action runs as the entity owner - so a stranger reading this
    # public route was told they owned it.
    is_owner = a.owner
    user_id = a.user.identity.id if a.user else None

    # Enforce view access for forums we host AND for replicas. Without this an
    # anonymous caller could read a private forum's name, banner and metadata -
    # directly from the owner's node, or out of a subscriber's replica.
    if not can_view_forum(a, forum["id"], user_id):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return

    # Determine permissions for current user
    if is_owner:
        can_manage = check_access(a, forum["id"], "manage")
        can_post = check_access(a, forum["id"], "post")
    elif is_community(forum):
        can_manage = False
        can_post = community_posting(forum)
    elif user_id:
        can_manage = False
        # Query owner for post access
        can_post = forum_permissions(user_id, forum["id"]).get("post", False)
    else:
        can_manage = False
        can_post = False

    permissions = {
        "view": True,
        "post": can_post,
        "manage": can_manage,
    }

    # Render banner markdown to HTML
    banner = forum.get("banner", "")
    if banner:
        forum["banner_html"] = mochi.text.markdown(banner)

    raw = forum_fingerprint(forum["id"])
    fp = raw[:3] + "-" + raw[3:6] + "-" + raw[6:]

    data = {
        "entity": True,
        "forum": destination_set(a, strip_forum_config(forum, a.user != None)),
        "permissions": permissions,
        "fingerprint": fp,
        "held": False,
    }
    # A signed-in caller's request reads their own storage, where get_forum
    # found the forum, so they hold it, and their default sort is theirs. An
    # anonymous one runs on the owner's storage: it holds nothing and is told
    # no one's sort.
    if a.user:
        data["held"] = True
        data["settings"] = mochi.db.row("select sort from settings where id=1") or {"sort": ""}
    return {"data": data}

# View a forum or list all forums
def action_view(a):
    forum_id = a.input("forum")
    server = a.input("server")
    user_id = a.user.identity.id if a.user else None

    if forum_id:
        forum = get_forum(forum_id)
        sort = a.input("sort") or "new"
        tags = a.inputs("tag")

        # Use the full entity ID from the database if we found the forum
        entity_id = forum["id"] if forum else forum_id

        # Only fetch remotely if we don't have the forum locally at all
        # Subscribed forums have local data via push sync
        is_remote = not forum

        # For remote forums, fetch via P2P
        if is_remote:
            if not user_id:
                a.error.label(401, "errors.not_logged_in")
                return

            # Can only fetch remote forums if we have a full entity ID
            # Fingerprints (9 chars) can't be used for P2P addressing
            if not mochi.text.valid(entity_id, "entity"):
                a.error.label(404, "errors.forum_not_found")
                return

            # Connect to specified server, or use directory lookup
            peer = mochi.remote.peer(server) if server else None
            if server and not peer:
                a.error.label(502, "errors.unable_to_connect_to_server")
                return

            # Request forum data via P2P
            response = mochi.remote.request(entity_id, "forums", "view", {"forum": entity_id, "sort": sort}, peer)
            if response.get("error"):
                remote_error(a, response, 403)
                return

            # Return remote data in same format as local view
            return {
                "data": {
                    "forum": {
                        "id": entity_id,
                        "name": response.get("name", ""),
                        "fingerprint": forum_fingerprint(entity_id),
                        "members": 0,
                        "updated": 0,
                        "can_manage": False,
                        "can_post": response.get("can_post", False),
                        "banner": response.get("banner", ""),
                        "banner_html": response.get("banner_html", ""),
                    },
                    "posts": strip_remote_urls(remote_clean(response.get("posts", []), entity_id)),
                    "member": None,
                    "can_manage": False,
                    "can_moderate": response.get("can_moderate", False),
                    "hasMore": False,
                    "nextCursor": None,
                    "remote": True,
                    "server": server,
                }
            }

        if not forum:
            a.error.label(404, "errors.forum_not_found")
            return

        # Enforce view access for forums we host AND for replicas. Without this
        # an anonymous caller could read a private forum's posts - directly from
        # the owner's node, or out of a subscriber's replica, which is what the
        # old "we own it" precondition let through on every subscription.
        if not can_view_forum(a, forum["id"], user_id):
            a.error.label(403, "errors.not_allowed_to_view_this_forum")
            return

        # Re-establish with the owner if this subscription has gone idle, and
        # fill one still filling.
        maybe_resubscribe(a, forum["id"])
        maybe_fill(a, forum["id"])

        # Converge our own content's status on the owner's, after answering.
        converge_schedule(user_id, forum["id"])

        # a.owner: core answers for the routed entity against the AUTHENTICATED
        # caller. owned() resolved through mochi.entity.get, and an anonymous request
        # to a public action runs as the entity owner - so a stranger reading this
        # public route was told they owned it.
        is_owner = a.owner
        forum["fingerprint"] = forum_fingerprint(forum["id"])
        # Render banner markdown to HTML
        banner = forum.get("banner", "")
        if banner:
            forum["banner_html"] = mochi.text.markdown(banner)

        # Get member info if user is logged in
        member = None
        if a.user:
            member = mochi.db.row("select * from members where forum=? and id=?", forum["id"], a.user.identity.id)

        # Pagination parameters
        limit_str = a.input("limit")
        limit = 20
        if limit_str and mochi.text.valid(limit_str, "natural"):
            limit = min(int(limit_str), 100)

        # Where this page resumes, and the order it resumes in.
        scored = page_scored(sort)
        cursor = page_cursor(a.input("cursor"), a.input("before"), scored)
        if cursor == False:
            a.error.label(400, "errors.invalid_data")
            return
        position = cursor["position"] if scored and cursor else 0
        started = cursor["started"] if scored and cursor and cursor["started"] > 0 else mochi.time.now()

        # Determine access permissions
        can_post = False
        can_moderate = moderating(a, forum)
        if is_owner:
            pass
        elif is_community(forum):
            can_post = community_posting(forum)
        elif user_id:
            can_post = forum_permissions(user_id, forum["id"]).get("post", False)

        # Get posts order
        order_p = get_post_order(sort, "p.", started)
        page_filter, page_args = page_where(cursor, "p.", sort == "old")

        # Get posts for this forum with pagination
        # Moderators see all posts; regular users see only approved or their own pending
        match = ""
        match_args = []
        wanted = True
        if len(tags) > 0:
            # Tag-filtered queries (AND logic — posts must have all specified tags)
            valid_tags = []
            for t in tags:
                vt = validate_tag(t)
                if vt:
                    valid_tags.append(vt)
            placeholders = ", ".join(["?" for _ in valid_tags])
            match = " and (select count(*) from tags t where t.object = p.id and lower(t.label) in (" + placeholders + ")) = " + str(len(valid_tags))
            match_args = valid_tags
            wanted = len(valid_tags) > 0
        if not can_moderate:
            match += " and " + SEEN
            match_args = match_args + [user_id or ""]

        pinned = []
        posts = []
        if wanted:
            if not cursor:
                pinned = mochi.db.rows("select p.* from posts p where p.forum=?" + match + " and p.pinned!=0 order by " + order_p, [forum["id"]] + match_args)
            posts = mochi.db.rows("select p.* from posts p where p.forum=?" + match + " and p.pinned=0" + page_filter + " order by " + order_p + " limit ? offset ?",
                [forum["id"]] + match_args + page_args + [limit + 1, position])

        # Check if there are more posts (we fetched limit+1)
        has_more = len(posts) > limit
        if has_more:
            posts = posts[:limit]

        # Calculate next cursor from the rows the order gave, before any are
        # left out below. nextCursor is what a client that predates cursor
        # sends back as before; cursor is the page's exact place.
        next_cursor = None
        page = None
        if has_more and len(posts) > 0:
            next_cursor, page = page_next(posts, scored, position, started, limit)
        posts = [reader_row(p, can_moderate) for p in unblocked(a, list(pinned) + list(posts))]

        im = get_interest_map(a)
        comment_counts, tags_by_post, votes_by_post = enrich_posts_batch(posts, user_id, can_moderate)
        for p in posts:
            p["fingerprint"] = forum.get("fingerprint") or forum_fingerprint(p["forum"])
            p["body_markdown"] = mochi.text.markdown(p["body"])
            if forum.get("sensitive"):
                p["sensitive"] = 1
            # Attachment metadata is stored locally at fan-out; bytes pull on
            # demand when served.
            p["attachments"] = attachment_list(p["id"], forum["id"])
            # Comment count, tags and the caller's vote all come from the
            # whole-page queries above.
            p["comments"] = comment_counts.get(p["id"], 0)
            p["tags"] = enrich_tags(tags_by_post.get(p["id"], []), im)
            if user_id:
                p["user_vote"] = votes_by_post.get(p["id"], "")

        # Re-rank by relevance if requested (ai = with AI reranking, interests = formula only)
        matches_info = []
        if sort in ("relevant", "ai", "interests") and user_id:
            posts, matches_info = score_posts_relevant(posts, forum, sort)

        resolve_match_labels(posts)

        # Add access flags to forum object (is_owner already set above)
        if is_owner:
            forum["can_manage"] = check_access(a, forum["id"], "manage")
            forum["can_post"] = check_access(a, forum["id"], "post")
            forum["can_moderate"] = can_moderate
        else:
            forum["can_manage"] = False
            forum["can_post"] = can_post
            forum["can_moderate"] = can_moderate

        has_ai = resolve_ai_account(0) != "" if user_id else False

        result = {
            "data": {
                "forum": destination_set(a, strip_forum_config(forum, a.user != None)),
                "posts": posts,
                "member": member,
                "can_manage": forum["can_manage"],
                "can_moderate": can_moderate,
                "hasMore": has_more,
                "nextCursor": next_cursor,
                "cursor": page,
                "hasAi": has_ai,
            }
        }

        # Add hint if relevance sort was requested but no interests exist
        if sort in ("relevant", "ai", "interests") and not matches_info:
            result["data"]["relevantFallback"] = True

        return result
    else:
        # List all forums
        sort = a.input("sort") or "new"
        order_by = get_post_order(sort)

        # Converge any of our own content whose status we may be holding stale,
        # after answering.
        converge_stale_status(a.user.identity.id if a.user else None)

        # access-ok: the list branch is -/list's, which is not public; the public :forum/-/posts route always carries its forum
        forums = mochi.db.rows("select * from forums order by updated desc")
        owned_ids = owned_set()
        # Only show approved posts or user's own pending posts. Bounded: this
        # cross-forum landing view runs per-post queries (attachments, comment
        # count, tags, vote), so an unbounded scan could approach the Starlark
        # compute limit on a large instance. The single-forum view paginates for older posts.
        if user_id:
            posts = mochi.db.rows("select * from posts where status='approved' or (status='pending' and member=?) order by pinned desc, " + order_by + " limit 100", user_id)
        else:
            posts = mochi.db.rows("select * from posts where status='approved' order by pinned desc, " + order_by + " limit 100")
        posts = unblocked(a, posts)

        # Add fingerprint and access flags to each forum
        # For owned forums, check locally. For subscribed forums, skip remote
        # access check (too slow for list view) - permissions checked on forum view
        for f in forums:
            f["fingerprint"] = forum_fingerprint(f["id"])
            if owned_ids.get(f["id"]):
                f["can_manage"] = check_access(a, f["id"], "manage")
                f["can_post"] = check_access(a, f["id"], "post")
                f["can_moderate"] = check_access(a, f["id"], "moderate")
            else:
                # Subscribers can never manage; defer post/moderate checks to forum view
                f["can_manage"] = False
                f["can_post"] = community_posting(f) if is_community(f) else False
                f["can_moderate"] = False

        # Build forum lookup map for O(1) access
        forum_map = {f["id"]: f for f in forums}

        im = get_interest_map(a)
        comment_counts, tags_by_post, votes_by_post = enrich_posts_batch(posts, user_id, False)
        for p in posts:
            # Get attachments for this post (local only - skip remote fetch for speed)
            p["body_markdown"] = mochi.text.markdown(p["body"])
            p["attachments"] = attachment_list(p["id"], p["forum"])
            # Find the forum for this post and add fingerprint
            forum = forum_map.get(p["forum"])
            p["fingerprint"] = forum["fingerprint"] if forum else forum_fingerprint(p["forum"])
            if forum and forum.get("sensitive"):
                p["sensitive"] = 1
            # Comment count, tags and the caller's vote come from the
            # whole-page queries above.
            p["comments"] = comment_counts.get(p["id"], 0)
            p["tags"] = enrich_tags(tags_by_post.get(p["id"], []), im)
            if user_id:
                p["user_vote"] = votes_by_post.get(p["id"], "")

        # Re-rank by relevance if requested, as the single-forum branch does.
        # Across forums there is no per-forum AI account, so the AI pass runs
        # against the caller's default one - the same account hasAi reports.
        matches_info = []
        if sort in ("relevant", "ai", "interests") and user_id:
            posts, matches_info = score_posts_relevant(posts, {}, sort)
        resolve_match_labels(posts)

        has_ai = resolve_ai_account(0) != "" if user_id else False
        # access-ok: the list branch is -/list's, which is not public (see above)
        settings = mochi.db.row("select sort from settings where id=1") or {"sort": ""}

        result = {
            "data": {
                "forums": [strip_forum_config(f) for f in forums],
                "posts": posts,
                "hasAi": has_ai,
                "settings": settings,
            }
        }

        # Hint if relevance sort was requested but the caller has no interests
        if sort in ("relevant", "ai", "interests") and not matches_info:
            result["data"]["relevantFallback"] = True

        return result

# Create new forum
def action_create(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    name = a.input("name")
    if not mochi.text.valid(name, "name"):
        a.error.label(400, "errors.invalid_name")
        return

    privacy = a.input("privacy") or "public"
    if privacy not in ["public", "private"]:
        a.error.label(400, "errors.invalid_privacy_setting")
        return

    # Create entity for the forum
    entity_id = mochi.entity.create("forum", name, privacy, "")
    if not entity_id:
        a.error.label(500, "errors.failed_to_create_forum_entity")
        return

    # Create forum record
    now = mochi.time.now()
    fp = forum_fingerprint(entity_id) or ""
    mochi.db.execute("replace into forums ( id, name, members, updated, fingerprint ) values ( ?, ?, ?, ?, ? )",
        entity_id, name, 1, now, fp)

    # Add creator as subscriber (they have implicit manage access as entity owner)
    mochi.db.execute("insert into members ( forum, id, name, subscribed ) values ( ?, ?, ?, ? ) on conflict ( forum, id ) do update set name=excluded.name, subscribed=excluded.subscribed", entity_id, a.user.identity.id, a.user.identity.name, now)

    # Set default access rules. The wildcard grants only apply to public
    # forums - a private forum's members get explicit grants from the owner
    # (access/set), and check_event_access default-denies without a rule.
    resource = "forum/" + entity_id
    creator = a.user.identity.id
    mochi.access.allow(creator, resource, "*", creator)  # Creator has full access
    if privacy == "public":
        mochi.access.allow("+", resource, "post", creator)   # Authenticated users can post
        mochi.access.allow("*", resource, "view", creator)   # Anyone can view

    return {
        "data": {"id": entity_id, "fingerprint": forum_fingerprint(entity_id)}
    }

# Create new post
# post_create writes a post as the user, with a title, body, link ("" for
# none), sensitive mark and language already validated: through their account
# into a community, on a forum we own, or submitted to the owner of one we
# subscribe to or do not hold. save(object) keeps the request's attachments
# and answers their rows. mentions is the ids the writer picked as mentioned
# (mention_ids), None from a client that sends none. given is the id the
# user's client chose for the post (identifier), None for one to be minted.
# Answers (result, None) or (None, failure).
def post_create(forum_input, user_id, user_name, title, body, link, sensitive, language, save, mentions=None, given=None):
    forum = get_forum(forum_input)
    id = identifier(given)
    chosen = id == given

    # A post sent again under the id its writer's client chose: once the
    # first has made the post, it is answered as the first was, and nothing
    # is done twice; while the first is
    # still under way it is told to wait. Any other holder of the id refuses
    # it. Every path saves the post's files before its row, so a create that
    # failed saving them leaves no row to be answered with, and a resend makes
    # the post afresh. The id is asked after again once this call holds it: a
    # first that made the post since the test before let go of it on ending.
    held = post_held(forum, forum_input, id, user_id, chosen)
    if held:
        return held
    if not chosen:
        return post_make(forum, forum_input, id, user_id, user_name, title, body, link, sensitive, language, save, mentions)
    if not creating_start(id):
        return None, (409, "errors.still_sending")
    held = post_held(forum, forum_input, id, user_id, chosen)
    if held:
        return held
    return post_make(forum, forum_input, id, user_id, user_name, title, body, link, sensitive, language, save, mentions)

# post_held(forum, forum_input, id, user_id, chosen) -> what a create under an
# id something here holds already answers: the post a resend asks for, as the
# first answered, or a refusal; None where nothing holds id.
def post_held(forum, forum_input, id, user_id, chosen):
    if not identifier_held(id):
        return None
    place = forum["id"] if forum else forum_input
    if chosen and post_repeat(id, place, user_id):
        return {"id": id, "forum": place}, None
    return None, (409, "errors.duplicate_id")

# post_make writes the post post_create has cleared to be made, under id;
# forum is the forums row forum_input names, None where this server holds
# none. Answers (result, None) or (None, failure).
def post_make(forum, forum_input, id, user_id, user_name, title, body, link, sensitive, language, save, mentions):
    now = mochi.time.now()

    # A community on another network takes the post through the user's
    # account there.
    if forum and is_community(forum):
        return community_post_create(forum, user_id, user_name, title, body, link, sensitive, language, save, id)

    # Check if forum exists locally
    if forum:
        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner processes locally
            if not check_access_user(user_id, forum["id"], "post"):
                return None, (403, "errors.not_allowed_to_post")

            # Check for restrictions
            restriction = check_restriction(forum["id"], user_id, "post")
            if restriction:
                return None, (403, "errors.restriction_" + restriction)

            # Moderator grant, computed once (the owner path is local, so
            # check_access equals check_access_remote here): it skips both the
            # rate limit and pre-moderation.
            is_moderator = check_access_user(user_id, forum["id"], "moderate")

            # Check rate limit (skip for moderators)
            if not is_moderator:
                if check_rate_limit(forum, user_id, "post"):
                    return None, (429, "errors.rate_limit_post")

            status = status_initial(forum, user_id, "post", is_moderator)

            # The files before the row: a save that fails leaves no post for
            # a resend to be answered with.
            if not kept(id):
                save(id)
            creating_race(id, "files")

            card = link_card(link)
            mochi.db.execute("replace into posts ( id, forum, member, name, title, body, status, created, updated, url, thumbnail, embed, sensitive, language, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
                id, forum["id"], user_id, user_name, title, body, status, now, now, card[0], card[1], card[2], sensitive, language, mention_stored(mention_kept(forum["id"], body, mentions)))
            creating_race(id, "row")

            mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])

            # Only broadcast if approved
            if status == "approved":
                # Published first: the record's id is stored on the row the
                # event is built from.
                group_publish_post(forum, user_id, id, title, body, card[0])
                broadcast_event(forum["id"], "post/create", post_wire(mochi.db.row("select * from posts where id=?", id)), user_id)
                mochi.db.commit.fire("posts", "insert", id)
                if body:
                    notify_mentions(forum["id"], id, body, user_id, user_name, "", mentions)

                # Schedule AI tagging
                if forum.get("ai_mode", ""):
                    mochi.schedule.after("schedule_ai_tag", {"forum": forum["id"], "post": id}, 0)
        else:
            # We're a subscriber - check access with owner first
            access_response = mochi.remote.request(forum["id"], "forums", "access/check", {
                "operations": ["post"],
                "user": user_id,
            })
            if not access_response.get("post", False):
                if access_response.get("error"):
                    return None, remote_failure(access_response, 403)
                return None, (403, "errors.not_allowed_to_post")

            # Save attachments locally, before the row (as for the owner's).
            attachments = kept(id) or save(id)
            creating_race(id, "files")

            card = link_card(link)
            submit_data = link_fields({"id": id, "title": title, "body": body, "sensitive": sensitive, "language": language}, card)
            if attachments:
                submit_data["attachments"] = [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "caption": att.get("caption", ""), "rank": att.get("rank", 0), "created": att.get("created", now)} for att in attachments]
            # The people picked as mentioned, for the owner to tell (an owner
            # that predates them ignores the field and matches by name).
            if mentions != None:
                submit_data["mentions"] = mentions

            # Save locally BEFORE announcing: the owner pulls attachment bytes
            # the moment it accepts, and its fetch responder resolves the forum
            # through this row.
            mochi.db.execute("replace into posts ( id, forum, member, name, title, body, status, created, updated, url, thumbnail, embed, sensitive, language, mentions ) values ( ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?, ?, ?, ?, ?, ? )",
                id, forum["id"], user_id, user_name, title, body, now, now, card[0], card[1], card[2], sensitive, language, mention_stored(mentions))

            remote, address = group_publish_post(forum, user_id, id, title, body, card[0])
            if remote:
                submit_data["remote"] = remote
                submit_data["address"] = address

            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "post/submit"},
                submit_data
            )

        follow(forum["id"], id)
        return {"id": id, "forum": forum["id"]}, None

    # Forum not found locally - send to remote forum
    if not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.forum_not_found")

    # Check access with remote forum owner
    access_response = mochi.remote.request(forum_input, "forums", "access/check", {
        "operations": ["post"],
        "user": user_id,
    })
    if not access_response.get("post", False):
        if access_response.get("error"):
            return None, remote_failure(access_response, 403)
        return None, (403, "errors.not_allowed_to_post")

    # Save attachments locally, before the row (as for the owner's).
    attachments = kept(id) or save(id)
    creating_race(id, "files")

    # Send post to remote forum owner with attachment metadata
    card = link_card(link)
    submit_data = link_fields({"id": id, "title": title, "body": body}, card)
    if attachments:
        submit_data["attachments"] = [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "caption": att.get("caption", ""), "rank": att.get("rank", 0), "created": att.get("created", now)} for att in attachments]

    # Record the post locally before announcing, for the same reason the
    # subscribed branch does: the owner's accept-time byte-pull resolves the
    # forum through this row. No forums row exists here, so the All-forums
    # list shows the post badged as an unknown forum until the
    # subscription lands.
    submit_data["sensitive"] = sensitive
    submit_data["language"] = language
    if mentions != None:
        submit_data["mentions"] = mentions
    mochi.db.execute("replace into posts ( id, forum, member, name, title, body, status, created, updated, url, thumbnail, embed, sensitive, language, mentions ) values ( ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?, ?, ?, ?, ?, ? )",
        id, forum_input, user_id, user_name, title, body, now, now, card[0], card[1], card[2], sensitive, language, mention_stored(mentions))

    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "post/submit"},
        submit_data
    )

    return {"id": id, "forum": forum_input}, None

def action_post_create(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    title = a.input("title")
    if not mochi.text.valid(title, "name"):
        a.error.label(400, "errors.invalid_title")
        return

    body = a.input("body")
    if not mochi.text.valid(body, "text"):
        a.error.label(400, "errors.invalid_body")
        return

    # Optional per-file captions: a JSON array of strings aligned with the
    # files' order, stored on the attachment rows and fanned out with them.
    captions = []
    captions_raw = a.input("captions")
    if captions_raw:
        decoded = json.decode(captions_raw, None)
        if type(decoded) != "list" or len(decoded) > 100:
            a.error.label(400, "errors.invalid_body")
            return
        for raw in decoded:
            caption = str(raw)
            if len(caption) > 1000:
                a.error.label(400, "errors.invalid_body")
                return
            captions.append(caption)

    # A link the post carries, with what a card shows of it (phase 14).
    link = post_link_input(a)
    if link == False:
        a.error.label(400, "errors.invalid_link")
        return
    link = link or ""

    # Whether the post is sensitive and what language it is in (phase 21).
    sensitive, language = post_marks(a)
    sensitive = sensitive or 0
    language = language or ""

    # A file that cannot be saved is refused before anything is begun.
    if not attachment_fits(a):
        a.error.label(413, "errors.upload_too_large")
        return

    result, failure = post_create(a.input("forum"), a.user.identity.id, a.user.identity.name, title, body, link, sensitive, language, lambda object: attachment_save(a, object, captions=captions), mention_ids(a.input("mentions")), given=a.input("id"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Search for forums
# Supports searching by name, entity ID, fingerprint (with or without hyphens), or URL
def action_search(a):
    search = a.input("search", "").strip()
    if not search:
        return {"data": {"results": []}}

    results = []

    # Check if search term is an entity ID (49-51 word characters)
    if mochi.text.valid(search, "entity"):
        entry = mochi.directory.get(search)
        if entry and entry.get("class") == "forum":
            results.append(entry)

    # Check if search term is a fingerprint (9 alphanumeric, with or without hyphens)
    fingerprint = search.replace("-", "")
    if mochi.text.valid(fingerprint, "fingerprint"):
        matches = mochi.directory.search("forum", "", True, fingerprint=fingerprint)
        for entry in matches:
            found = False
            for r in results:
                if r.get("id") == entry.get("id"):
                    found = True
                    break
            if not found:
                results.append(entry)

    # Check if search term is a URL (e.g., https://example.com/forums/ENTITY_ID)
    if search.startswith("http://") or search.startswith("https://"):
        # Extract entity ID from URL
        url = search
        if "/forums/" in url:
            parts = url.split("/forums/", 1)
            forum_path = parts[1]
            # Handle query parameter format: ?forum=ENTITY_ID
            if forum_path.startswith("?forum="):
                forum_id = forum_path[7:]
                if "&" in forum_id:
                    forum_id = forum_id.split("&")[0]
                if "#" in forum_id:
                    forum_id = forum_id.split("#")[0]
            else:
                # Path format: /forums/ENTITY_ID or /forums/ENTITY_ID/...
                forum_id = forum_path.split("/")[0] if "/" in forum_path else forum_path
                if "?" in forum_id:
                    forum_id = forum_id.split("?")[0]
                if "#" in forum_id:
                    forum_id = forum_id.split("#")[0]

            if mochi.text.valid(forum_id, "entity"):
                entry = mochi.directory.get(forum_id)
                if entry and entry.get("class") == "forum":
                    # Avoid duplicates
                    found = False
                    for r in results:
                        if r.get("id") == entry.get("id"):
                            found = True
                            break
                    if not found:
                        results.append(entry)
            # Try as fingerprint - filter in the directory query rather than
            # loading every forum and scanning (matches the standalone case).
            elif mochi.text.valid(forum_id, "fingerprint"):
                for entry in mochi.directory.search("forum", "", True, fingerprint=forum_id.replace("-", "")):
                    found = False
                    for r in results:
                        if r.get("id") == entry.get("id"):
                            found = True
                            break
                    if not found:
                        results.append(entry)
                    break

    # Also search by name
    name_results = mochi.directory.search("forum", search, True)
    for entry in name_results:
        # Avoid duplicates
        found = False
        for r in results:
            if r.get("id") == entry.get("id"):
                found = True
                break
        if not found:
            results.append(entry)

    # Annotate results with subscription status from local members table.
    # Directory entries may be frozen dicts, so copy before adding fields.
    if a.user and results:
        user_id = a.user.identity.id
        annotated = []
        for entry in results:
            entry_id = entry.get("id", "")
            if entry_id and mochi.db.exists("select id from members where forum=? and id=?", entry_id, user_id):
                e = dict(entry)
                e["subscribed"] = True
                annotated.append(e)
            else:
                annotated.append(entry)
        results = annotated

    return {"data": {"results": results}}

# Get recommended forums from the recommendations service
# Read the user's BCP 47 language tag, or "en" if unset / anonymous
def user_language(a):
    if not a.user:
        return "en"
    preference = a.user.preference.get("language")
    if not preference:
        return "en"
    return str(preference).strip().lower()

def action_recommendations(a):
    # Get user's existing forums (owned or subscribed)
    existing_ids = set()
    forums = mochi.db.rows("select id from forums")
    for f in forums:
        existing_ids.add(f["id"])

    # Recommendations from the service, cached for an hour
    items = recommendation_list("forum", user_language(a))
    if items == None:
        return {"status": 500, "error": mochi.app.label("errors.recommendations_unavailable"), "data": {"forums": []}}

    recommendations = []

    # Get the server location from the recommendations entity so subscribers can reach the forums
    rec_dir = mochi.directory.get(recommendation_entity)
    rec_server = ""
    if rec_dir:
        rec_server = rec_dir.get("location", "")

    for item in items:
        entity_id = item.get("entity", "")
        # The recommendations service is remote; a malformed entity would raise
        # in mochi.entity.fingerprint and abort the handler, so skip it.
        if entity_id and mochi.text.valid(entity_id, "entity") and entity_id not in existing_ids:
            recommendations.append({
                "id": entity_id,
                "name": item.get("name", ""),
                "blurb": item.get("blurb", ""),
                "fingerprint": forum_fingerprint(entity_id),
                "server": rec_server,
            })

    return {"data": {"forums": recommendations}}

# Probe a remote forum by URL
def action_probe(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    user_id = a.user.identity.id

    url = a.input("url")
    if not url:
        a.error.label(400, "errors.no_url_provided")
        return

    # mochi://<peer>/<entity> - a share link pins the owner's peer directly,
    # so a private forum (never directory-listed) resolves without a hostname.
    if url.startswith("mochi://"):
        rest = url[len("mochi://"):]
        if "/" not in rest:
            a.error.label(400, "errors.invalid_url")
            return
        link_peer, path = rest.split("/", 1)
        link_forum = path.split("/")[0]
        if not link_peer or not mochi.text.valid(link_forum, "entity"):
            a.error.label(400, "errors.invalid_url")
            return
        response = mochi.remote.request(link_forum, "forums", "information", {"forum": link_forum}, link_peer)
        if response.get("error"):
            remote_error(a, response, 404)
            return
        return {"data": {
            "id": link_forum,
            "name": response.get("name", ""),
            "fingerprint": response.get("fingerprint", ""),
            "class": "forum",
            "peer": link_peer,  # subscribe pins the same peer for its initial sync
            "remote": True
        }}

    # Parse URL to extract server and forum ID
    # Expected formats:
    #   https://example.com/forums/ENTITY_ID
    #   https://example.com/forums/?forum=ENTITY_ID
    #   http://example.com/forums/ENTITY_ID
    #   example.com/forums/ENTITY_ID
    server = ""
    forum_id = ""
    protocol = "https://"

    # Extract and preserve protocol prefix
    if url.startswith("https://"):
        protocol = "https://"
        url = url[8:]
    elif url.startswith("http://"):
        protocol = "http://"
        url = url[7:]

    # Split by /forums/ to get server and forum ID
    if "/forums/" in url:
        parts = url.split("/forums/", 1)
        server = protocol + parts[0]
        # Forum ID is everything after /forums/ up to next / or end
        forum_path = parts[1]

        # Handle query parameter format: ?forum=ENTITY_ID
        if forum_path.startswith("?forum="):
            forum_id = forum_path[7:]  # Remove "?forum="
            # Strip any additional query params or fragments
            if "&" in forum_id:
                forum_id = forum_id.split("&")[0]
            if "#" in forum_id:
                forum_id = forum_id.split("#")[0]
        elif "/" in forum_path:
            forum_id = forum_path.split("/")[0]
        else:
            forum_id = forum_path
            # Strip any query params or fragments from path format
            if "?" in forum_id:
                forum_id = forum_id.split("?")[0]
            if "#" in forum_id:
                forum_id = forum_id.split("#")[0]
    else:
        a.error.label(400, "errors.invalid_url_format_expected_https_server_forums_forum_id")
        return

    if not server or server == protocol:
        a.error.label(400, "errors.invalid_url")
        return

    if not forum_id or (not mochi.text.valid(forum_id, "entity") and not mochi.text.valid(forum_id, "fingerprint")):
        a.error.label(400, "errors.could_not_extract_valid_forum_id_from_url")
        return

    # Connect to server and query forum info
    peer = mochi.remote.peer(server)
    if not peer:
        a.error.label(502, "errors.unable_to_connect_to_server")
        return

    response = mochi.remote.request(forum_id, "forums", "information", {"forum": forum_id}, peer)
    if response.get("error"):
        remote_error(a, response, 404)
        return

    # Return forum info as a directory-like entry
    return {"data": {
        "id": forum_id,
        "name": response.get("name", ""),
        "fingerprint": response.get("fingerprint", ""),
        "class": "forum",
        "server": server,
    }}

# Edit forum members
def action_members_edit(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    if not check_access(a, forum["id"], "manage"):
        a.error.label(403, "errors.not_allowed")
        return

    members = mochi.db.rows("select * from members where forum=?", forum["id"])

    return {
        "data": {
            "forum": forum,
            "members": members
        }
    }

def action_member_search(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    # Being logged in is not being a member: without this, any authenticated
    # user could enumerate a private forum's roster by name fragment. The
    # sibling roster actions (members/edit, members/save) require manage.
    if not can_view_forum(a, forum["id"], a.user.identity.id):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return
    query = (a.input("q") or "").lower().strip()
    # The roster is the owner's: a member's copy of a forum held elsewhere
    # holds only their own row, so the owner is asked (event_members_search),
    # and its answer kept to members by id and name.
    if mochi.text.valid(forum["id"], "entity") and not owned(forum["id"]):
        response = mochi.remote.request(forum["id"], "forums", "members/search", {"query": query})
        if response.get("error"):
            remote_error(a, response, 403)
            return
        members = []
        listed = response.get("members")
        for member in (listed if type(listed) in ("list", "tuple") else []):
            if len(members) >= MEMBERS_FOUND:
                break
            if type(member) == "dict" and mochi.text.valid(member.get("id"), "entity") and mochi.text.valid(member.get("name"), "name"):
                members.append({"id": member["id"], "name": member["name"]})
        return {"data": {"members": members}}
    return {"data": {"members": members_found(forum["id"], query)}}

# The most members a search answers.
MEMBERS_FOUND = 20

# members_found(forum_id, query) -> the forum's members whose name holds the
# query, case ignored, or the first of them for no query; at most
# MEMBERS_FOUND.
def members_found(forum_id, query):
    if query:
        escaped = query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        members = mochi.db.rows(
            "select id, name from members where forum=? and lower(name) like ? escape '\\' limit ?",
            forum_id, "%" + escaped + "%", MEMBERS_FOUND)
    else:
        members = mochi.db.rows("select id, name from members where forum=? limit ?", forum_id, MEMBERS_FOUND)
    return members or []

# Save forum members (deprecated - use access endpoints instead)
# Kept for removing members from the forum
def action_members_save(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    if not check_access(a, forum["id"], "manage"):
        a.error.label(403, "errors.not_allowed")
        return

    # Handle member removal
    remove_id = a.input("remove")
    if remove_id and remove_id != a.user.identity.id:
        if mochi.db.exists("select 1 from members where forum=? and id=?", forum["id"], remove_id):
            member_drop(forum["id"], remove_id)
        # Revoke all access
        resource = "forum/" + forum["id"]
        for op in ACCESS_LEVELS + ["manage", "*"]:
            mochi.access.revoke(remove_id, resource, op)
        group_refresh(forum["id"])

    # Update member count
    members = mochi.db.rows("select id from members where forum=?", forum["id"])
    mochi.db.execute("update forums set members=?, updated=? where id=?", len(members), mochi.time.now(), forum["id"])

    # Broadcast updated member count
    broadcast_event(forum["id"], "update", {"members": len(members)}, a.user.identity.id)

    return {
        "data": {"forum": forum}
    }

# Proxy a member's person asset for the roster. Manage-gated like the roster,
# and bound to the member table so it proxies nobody else.
def action_member_asset(a):
    asset = a.input("asset")
    if asset not in _PERSON_ASSETS:
        a.error.label(404, "errors.unknown_asset")
        return
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not check_access(a, forum["id"], "manage"):
        a.error.label(403, "errors.not_allowed")
        return
    user = a.input("user")
    if not mochi.text.valid(user, "entity") or not mochi.db.exists("select 1 from members where forum=? and id=?", forum["id"], user):
        a.error.label(404, "errors.unknown_asset")
        return
    return stream_asset(a, user, "people", asset)

# Clear notifications for a specific forum
def action_notifications_clear(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum = get_forum(a.input("forum"))
    if forum:
        mochi.service.call("notifications", "clear/object", forum["id"])
    return {"data": {"success": True}}

# The activity notifications a user can turn on for a forum, each off until
# they do: every new post, a reply to one of their own posts or comments, and
# every reply.
NOTIFICATION_KINDS = ["post", "reply", "comment"]

def notification_settings(forum_id):
    enabled = [r["kind"] for r in mochi.db.rows("select kind from notifications where forum=?", forum_id) or []]
    return {kind: kind in enabled for kind in NOTIFICATION_KINDS}

# The user's activity notifications for a forum they hold.
def action_notifications(a):
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    return {"data": notification_settings(forum["id"])}

# Turn one of the user's activity notifications for a forum on or off.
def action_notifications_set(a):
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    kind = a.input("kind", "")
    if kind not in NOTIFICATION_KINDS:
        a.error.label(400, "errors.invalid_notification")
        return
    enabled = a.input("enabled", "")
    if enabled in ("1", "true"):
        mochi.db.execute("insert or ignore into notifications ( forum, kind ) values ( ?, ? )", forum["id"], kind)
    elif enabled in ("0", "false"):
        mochi.db.execute("delete from notifications where forum=? and kind=?", forum["id"], kind)
    else:
        a.error.label(400, "errors.invalid_data")
        return
    return {"data": notification_settings(forum["id"])}

# notify_activity raises the local user's activity notification for a post, or
# for `comment` on it, that has just become visible in `forum`: "reply" for a
# reply to them, "thread" for any reply in a post they follow, else "comment".
# `me` is the local user's identity. Their own work raises nothing, and nor
# does anything that @mentions them, which the mention notification already
# reports.
def notify_activity(forum, me, post, comment=None):
    if not me:
        return
    settings = notification_settings(forum["id"])
    followed = comment != None and mochi.db.exists("select post from follows where forum=? and post=?", forum["id"], post["id"])
    if not any(settings.values()) and not followed:
        return
    item = comment or post
    if item["member"] == me:
        return
    member = mochi.db.row("select name from members where forum=? and id=?", forum["id"], me)
    if member and mention_reaches(me, member["name"], item["body"], item.get("mentions")):
        return

    fp = forum_fingerprint(forum["id"])
    url = "/forums/" + fp + "/" + post["id"] if fp else "/forums"

    if not comment:
        if settings["post"]:
            body = mochi.app.label("notifications.body.post", author=post["name"], forum=forum["name"])
            notify("post", forum["id"], post["title"], body, url, event_id="post:" + post["id"])
        return

    # A reply to the user is a comment directly under their post, or under one
    # of their comments. All replies includes replies to the user, which keep
    # their own wording.
    if comment["parent"]:
        reply = mochi.db.exists("select id from comments where id=? and forum=? and member=?", comment["parent"], forum["id"], me)
    else:
        reply = post["member"] == me
    if reply and (settings["reply"] or settings["comment"]):
        kind = "reply"
    elif followed:
        kind = "thread"
    elif settings["comment"]:
        kind = "comment"
    else:
        return
    body = mochi.app.label("notifications.body." + kind, author=comment["name"], excerpt=text_cut_plain(comment["body"].strip(), 80))
    notify(kind, forum["id"], post["title"], body, url, event_id=kind + ":" + comment["id"])

# The identity of a forum's owner, whose activity notifications the forum's
# own server raises.
def forum_owner(forum_id):
    entity = mochi.entity.info(forum_id)
    return entity.get("creator", "") if entity else ""

# Follow a post in a forum we hold, so every reply in it notifies.
def follow(forum_id, post_id):
    mochi.db.execute("insert or ignore into follows ( forum, post ) values ( ?, ? )", forum_id, post_id)

def action_post_follow(a):
    return follow_set(a, True)

def action_post_unfollow(a):
    return follow_set(a, False)

def follow_set(a, following):
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    post_id = a.input("post")
    if not mochi.db.exists("select id from posts where id=? and forum=?", post_id, forum["id"]):
        a.error.label(404, "errors.post_not_found")
        return
    if following:
        follow(forum["id"], post_id)
    else:
        mochi.db.execute("delete from follows where forum=? and post=?", forum["id"], post_id)
    return {"data": {"following": following}}

def action_sort_set_default(a):
    """Set the user's default post sort (applied to All forums and to forums with no override)."""
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return
    sort = a.input("sort", "")
    if sort not in VALID_SORTS:
        a.error.label(400, "errors.invalid_sort")
        return
    mochi.db.execute("update settings set sort=? where id=1", sort)
    return {"data": {"sort": sort}}

def action_sort_set_forum(a):
    """Set the post sort for a specific forum (empty string clears the override)."""
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    sort = a.input("sort", "")
    if sort not in VALID_SORTS:
        a.error.label(400, "errors.invalid_sort")
        return
    mochi.db.execute("update forums set sort=? where id=?", sort, forum["id"])
    return {"data": {"sort": sort}}

# Subscribe to a forum
# Produce a mochi://<server-peer>/<forum> share link for a forum the caller
# owns. The link conveys location only - a private forum still requires the
# owner to grant view access before a subscriber is accepted.
def action_share(a): # forums_share
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum_id = a.input("forum")
    if not mochi.text.valid(forum_id, "entity"):
        a.error.label(400, "errors.invalid_id")
        return
    if not owned(forum_id):  # gated on a.user above
        a.error.label(403, "errors.not_forum_owner")
        return
    peer = mochi.server.id()
    return {"data": {"link": "mochi://" + peer + "/" + forum_id, "peer": peer, "forum": forum_id}}

# forum_subscribe subscribes the user to a forum on another server, reached
# through the peer of a share link, a named server, or the directory. Answers
# (result, None) or (None, failure).
def forum_subscribe(forum_id, user_id, user_name, server, peer):
    if not mochi.text.valid(forum_id, "entity"):
        return None, (400, "errors.invalid_id")

    # Check if already subscribed
    if mochi.db.exists("select id from members where forum=? and id=?", forum_id, user_id):
        return {"already_subscribed": True}, None

    # Get forum info from remote server or directory
    schema = None
    address = ""
    sensitive = 0
    if peer or server:
        if not peer:
            peer = mochi.remote.peer(server)
        if not peer:
            return None, (502, "errors.unable_to_connect_to_server")
        response = mochi.remote.request(forum_id, "forums", "information", {"forum": forum_id}, peer)
        if response.get("error"):
            return None, remote_failure(response, 404)
        forum_name = response.get("name", "")
        address = response.get("address", "")
        sensitive = response.get("sensitive", 0)
    else:
        # Use directory lookup when no server specified
        directory = mochi.directory.get(forum_id)
        if not directory:
            return None, (404, "errors.forum_not_found_in_directory")
        forum_name = directory["name"]
        # A test's directory row naming no location (development "fail/location").
        server = "" if development("fail/location", False) else directory.get("location", "")
        if server:
            peer = mochi.remote.peer(server)
            if peer:
                # Where the forum is a community on the fediverse (phase 20).
                information = mochi.remote.request(forum_id, "forums", "information", {"forum": forum_id}, peer)
                if information and not information.get("error"):
                    address = information.get("address", "")
                    sensitive = information.get("sensitive", 0)

    # Create local forum record
    now = mochi.time.now()
    fp = forum_fingerprint(forum_id) or ""
    # populated=0 until a pull of the owner's schema completes (schema_completed).
    # The forum is held before the schema is asked for, so what the owner
    # broadcasts once asking registered us lands.
    mochi.db.execute("""replace into forums ( id, name, members, updated, server, fingerprint, populated, address, sensitive ) values ( ?, ?, ?, ?, ?, ?, 0, ?, ? )""",
        forum_id, forum_name, 0, now, server or ("p2p/" + peer if peer else ""), fp, address if remote_ok(address) else "", 1 if sensitive else 0)

    # Add self as subscriber
    mochi.db.execute("insert into members ( forum, id, name, subscribed ) values ( ?, ?, ?, ? ) on conflict ( forum, id ) do update set name=excluded.name, subscribed=excluded.subscribed", forum_id, user_id, user_name, now)

    # The schema, asked for as a subscriber: the owner registers us before it
    # reads the first part, so nothing changes between the two unseen. A pull
    # whose first part arrived is under way, and stamps synced so the owner's
    # answer to the subscribe does not start another (event_update_event). A
    # test has this pull go unanswered (development "fail/subscribe").
    if peer and not development("fail/subscribe", False):
        schema = schema_fetch(forum_id, peer, SCHEMA_START, user_name)
    pulling = schema and not schema.get("error")
    if pulling:
        mochi.db.execute("update forums set synced=? where id=?", mochi.time.now(), forum_id)

    # Send subscribe message to forum owner. A private forum is not in the
    # directory, so when the subscription came via a share link (or the
    # directory row carried a location we resolved), pin that peer. It goes
    # before the schema is applied, so a pull that stops short still leaves a
    # subscription, and the owner's answer to it pulls the schema again when
    # this one never arrived.
    if peer:
        mochi.message.send.peer(peer,
            {"from": user_id, "to": forum_id, "service": "forums", "event": "subscribe"},
            {"name": user_name})
    else:
        mochi.message.send(
            {"from": user_id, "to": forum_id, "service": "forums", "event": "subscribe"},
            {"name": user_name},
            []
        )
    mochi.broadcast.touch(forum_id)

    # Import the first part, so the newest posts are here at once, and answer:
    # each further part may take 30 seconds to arrive, past what a client waits
    # for the subscribe. A continuation (schedule_schema) takes the rest, and
    # schema_completed tells an open page when the last part lands.
    if pulling and insert_forum_schema(forum_id, schema, peer, budget=0):
        schema_completed(forum_id)

    return {"fingerprint": forum_fingerprint(forum_id)}, None

def action_subscribe(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    # "peer" is from a mochi://<peer>/<forum> share link
    result, failure = forum_subscribe(a.input("forum"), a.user.identity.id, a.user.identity.name, a.input("server"), a.input("peer"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Force a fresh schema pull from the forum owner. The subscriber-side
# event handlers self-heal via request_resync on the next inbound event;
# this action lets the UI or a user trigger it explicitly. It answers after the
# first part, as a subscribe does: each further part may take 30 seconds to
# arrive, past what a client waits. A continuation takes the rest, and synced
# says whether the first was the last. It starts at once, whatever pull is under
# way or ran in the last minute.
def action_resync(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if owned(forum["id"]):
        # Owners are the canonical source; nothing to resync from.
        return {"data": {"synced": False}}
    synced = request_resync(forum["id"], budget=0, force=True)
    return {"data": {"synced": synced}}

# Unsubscribe from forum
# forum_unsubscribe leaves a forum, or a community through its account, and
# drops its rows here. Answers (result, None) or (None, failure).
def forum_unsubscribe(forum_input, user_id):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if is_community(forum):
        return community_unsubscribe(forum)

    # Cannot unsubscribe from own forum
    if owned(forum["id"]):
        return None, (400, "errors.cannot_unsubscribe_own_forum")

    # Delete all local data for this forum
    forum_drop(forum["id"])
    rss_tokens_revoke(forum["id"])

    # Notify forum owner
    registration_send(forum["server"],
        {"from": user_id, "to": forum["id"], "service": "forums", "event": "unsubscribe"},
        {})

    return {}, None

def action_unsubscribe(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = forum_unsubscribe(a.input("forum"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Revoke a forum's RSS access tokens (the core tokens, not just the rss rows) so a
# removed forum's ?token= URL stops authenticating. No-op when the forum has no RSS
# tokens, so it is safe to call from every forum-removal path.
def rss_tokens_revoke(entity_id):
    for r in mochi.db.rows("select token from rss where entity=?", entity_id) or []:
        mochi.token.delete(r["token"])
    mochi.db.execute("delete from rss where entity=?", entity_id)

# forum_drop(forum_id) deletes a forum held here and every row scoped to it. Its
# pending pulls are cancelled, and the forums row goes before the rows it holds,
# so a pull of the forum under way stops and purges what it imports after this
# (schema_held); the members and votes that reference it go just before it.
def forum_drop(forum_id):
    pull_cancel(forum_id)
    mochi.db.execute("delete from votes where forum=?", forum_id)
    mochi.db.execute("delete from members where forum=?", forum_id)
    mochi.db.execute("delete from forums where id=?", forum_id)
    purge_forum_rows(forum_id)

# pull_cancel(forum_id) cancels a forum's pending pulls: the continuations of
# a pull under way and the fills of a subscription still filling. Left pending
# past a drop, one would run for a subscription made again before it came due,
# and mark the new one whole before the new one's own pull had every part.
def pull_cancel(forum_id):
    for scheduled in mochi.schedule.list():
        if scheduled.event in ["schedule_schema", "schedule_fill"] and scheduled.data.get("forum") == forum_id:
            scheduled.cancel()

# Delete every row scoped to a forum (owner delete, or a member dropping the local
# replica on unsubscribe). tags key on post/comment id, so resolve them before the
# posts/comments they reference are removed. part is the part a pull imported
# into a forum dropped while it landed, whose tags and attachments go by the ids
# it names (purge_part): the drop's own purge may delete a post after the part
# hung them on it, and a purge that looks for them through the posts then finds
# none.
def purge_forum_rows(forum_id, part=None):
    if part != None:
        purge_part(forum_id, part)
    mochi.db.execute("delete from holdings where forum=?", forum_id)
    mochi.db.execute("delete from notifications where forum=?", forum_id)
    mochi.db.execute("delete from permissions where forum=?", forum_id)
    mochi.db.execute("delete from follows where forum=?", forum_id)
    mochi.db.execute("delete from tags where object in (select id from posts where forum=?) or object in (select id from comments where forum=?)", forum_id, forum_id)
    mochi.db.execute("delete from score_cache where forum=?", forum_id)
    mochi.db.execute("delete from reports where forum=?", forum_id)
    mochi.db.execute("delete from restrictions where forum=?", forum_id)
    mochi.db.execute("delete from moderation where forum=?", forum_id)
    mochi.db.execute("delete from votes where forum=?", forum_id)
    # The library sweep only removes files with no row, so the rows must go
    # here or every image the forum carried stays on disk forever.
    for row in mochi.db.rows("select id from posts where forum=?", forum_id) or []:
        attachment_clear(row["id"])  # attachment-ok: callers purge a forum the user left or deleted, or one its owner withdrew
    for row in mochi.db.rows("select id from comments where forum=?", forum_id) or []:
        attachment_clear(row["id"], kind="comment")  # attachment-ok: as above
    development_hold("purge", {"forum": forum_id, "pulled": part != None})
    mochi.db.execute("delete from comments where forum=?", forum_id)
    mochi.db.execute("delete from posts where forum=?", forum_id)

# purge_part(forum_id, part) clears the tags and attachments a pull's part hung
# on the ids it names: its posts, its comments and the objects of its tags. An id
# a post or comment of another forum holds was never the part's to write to.
def purge_part(forum_id, part):
    if type(part) != "dict":
        return
    named = []
    for table, kind in [("posts", "object"), ("comments", "comment")]:
        for row in part.get(table) or []:
            if type(row) == "dict":
                named.append((row.get("id"), kind))
    for row in part.get("tags") or []:
        if type(row) == "dict":
            named.append((row.get("object"), None))
    for id, kind in named:
        if type(id) != "string" or not mochi.text.valid(id, "id"):
            continue
        if mochi.db.exists("select 1 from posts where id=? and forum!=? union all select 1 from comments where id=? and forum!=?", id, forum_id, id, forum_id):
            continue
        mochi.db.execute("delete from tags where object=?", id)
        if kind:
            attachment_clear(id, kind=kind)  # attachment-ok: the part's own rows, of a forum dropped while it landed; another forum's ids are left

# Delete a forum (owner only)
def action_delete(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum_id = a.input("forum")
    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # Only owner can delete
    if not owned(forum["id"]):
        a.error.label(403, "errors.only_the_owner_can_delete_this_forum")
        return

    # A forum published as a community takes its group account with it, and
    # with that what the community published and its followers, which signing
    # in again does not bring back: step-up gated, as core gates removing a
    # hosted account (group_unpublish).
    if group_account(forum) and not mochi.user.session.reauthenticate(a.input("token", "")):
        a.error.label(400, "errors.reauthentication_required")
        return

    # Tell subscribers to purge their replica, while the fan-out roster and the
    # entity still exist. Without this a deleted forum lingers as live rows on
    # every far side forever (handled by event_forum_delete_event).
    broadcast_event(forum["id"], "forum/delete", {})

    group_unpublish(forum)

    # Delete all local data
    forum_drop(forum["id"])
    rss_tokens_revoke(forum["id"])

    # Revoke every access rule on this resource, not just the "*" subject's.
    # Per-user grants (moderators, invited members) would otherwise be orphaned
    # in the system database after the forum and its entity are gone.
    resource = "forum/" + forum["id"]
    for rule in (mochi.access.list.resource(resource) or []):
        subject = rule.get("subject")
        operation = rule.get("operation")
        if subject and operation:
            mochi.access.revoke(subject, resource, operation)

    # Delete the entity
    mochi.entity.delete(forum["id"])

    return {
        "data": {}
    }

# Rename a forum
def action_rename(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum_id = a.input("forum")
    if not mochi.text.valid(forum_id, "entity"):
        a.error.label(400, "errors.invalid_forum_id")
        return

    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # Only owner can rename
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_forum_owner")
        return

    name = a.input("name")
    if not name or not mochi.text.valid(name, "name"):
        a.error.label(400, "errors.invalid_name")
        return

    # Update entity (triggers directory update and timestamp reset for public forums)
    mochi.entity.update(forum_id, name=name)

    # Update local forums table
    mochi.db.execute("update forums set name=?, updated=? where id=?", name, mochi.time.now(), forum_id)

    # Broadcast to members
    broadcast_event(forum_id, "update", {"name": name})
    group_refresh(forum_id)

    return {"data": {"success": True}}

# Get banner text (owner only, for settings editor)
def action_banner_get(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum_id = a.input("forum")
    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_forum_owner")
        return
    return {"data": {"banner": forum.get("banner", "")}}

# Set banner text (owner only)
def action_banner_set(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum_id = a.input("forum")
    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_forum_owner")
        return
    banner = a.input("banner", "")
    if len(banner) > 10000:
        a.error.label(400, "errors.banner_too_long")
        return
    mochi.db.execute("update forums set banner=? where id=?", banner, forum["id"])
    group_refresh(forum["id"])
    broadcast_event(forum["id"], "update", {"banner": banner})
    return {"data": {"success": True}}

# thread_tree(comments, can_vote, can_comment) -> the comment tree of a thread
# gathered flat from its owner: newest first among siblings, as the owner
# orders a thread it answers whole. Each id is placed once and the walk has a
# depth cap: the rows are the owner's word, and `parent` is not a foreign key,
# so a hostile chain can point anywhere. Sorting and grouping read only values
# of the type they compare, so a row of another shape cannot raise.
def thread_tree(comments, can_vote, can_comment):
    children = {}
    seen = {}
    for c in sorted([c for c in comments if type(c) == "dict"], key=lambda c: number(c.get("created")), reverse=True):
        identifier = c.get("id")
        parent = c.get("parent")
        if type(parent) != "string":
            parent = ""
        if type(identifier) != "string" or not identifier or identifier in seen or parent == identifier:
            continue
        seen[identifier] = True
        children.setdefault(parent, []).append(c)
    placed = {}

    def branch(parent_id, depth):
        if depth > 100:
            return []
        out = []
        for c in children.get(parent_id, []):
            if c["id"] in placed:
                continue
            placed[c["id"]] = True
            c["children"] = branch(c["id"], depth + 1)
            c["can_vote"] = can_vote
            c["can_comment"] = can_comment
            out.append(c)
        return out

    return branch("", 0)

# View a post with comments
def action_post_view(a):
    post_id = a.input("post")
    forum_id = a.input("forum")
    server = a.input("server")
    # The post as the forum's list shows it, for a page changing the one it
    # holds: its comments counted, and no thread, which for a community is read
    # from another server. A poll of a community tells an open page of every
    # post it read, and the page asks for each.
    listed = a.input("listed") == "true"
    user_id = a.user.identity.id if a.user else None

    # Bind the post to the route forum when we hold that forum, so a post can't
    # be rendered through a different forum's URL (event_post_view already scopes
    # by forum). A route naming a forum we don't hold locally falls through to
    # the remote fetch below.
    route = get_forum(forum_id) if forum_id else None
    if route:
        post = mochi.db.row("select * from posts where id=? and forum=?", post_id, route["id"])
    else:
        post = mochi.db.row("select * from posts where id=?", post_id)

    # If post not found locally, fetch remotely (via server param or directory lookup)
    if not post and forum_id:
        if not user_id:
            a.error.label(401, "errors.not_logged_in")
            return

        # Connect to specified server, or use directory lookup
        peer = mochi.remote.peer(server) if server else None
        if server and not peer:
            a.error.label(502, "errors.unable_to_connect_to_server")
            return

        # Request post data via P2P, the thread part by part. A thread that
        # stopped short is refused rather than shown short.
        response, lists, complete = part_gather(forum_id, "post/view", {"forum": forum_id, "post": post_id}, peer, THREAD_SPECS, ["comments"], development("views/time", VIEW_TIME))
        if response.get("error"):
            remote_error(a, response, 403)
            return
        if lists != None:
            if not complete:
                a.error.label(502, "errors.remote")
                return
            response.pop("part", None)
            response.pop("next", None)
            response["comments"] = thread_tree(lists["comments"], response.get("can_vote", False), response.get("can_comment", False))

        # The answer names the forum and every post and comment in it; the
        # forum is the one asked for, and a row whose ids are not this app's
        # is dropped, so the other server cannot choose what the reader's
        # client requests.
        forum = remote_forum(forum_id, response.get("forum"))
        if not forum:
            a.error.label(502, "errors.remote")
            return
        response = remote_clean(response, forum)
        post = response.get("post")
        if type(post) != "dict" or not post.get("id") or not remote_valid(post):
            a.error.label(502, "errors.remote")
            return
        return {"data": strip_remote_urls(response)}

    if not post:
        a.error.label(404, "errors.post_not_found")
        return

    forum = get_forum(post["forum"])
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # Enforce view access for forums we host AND for replicas. Without this an
    # anonymous caller could read a private forum's post and its comments out of
    # a subscriber's replica.
    if not can_view_forum(a, forum["id"], user_id):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return

    # Converge our own content's status on the owner's, after answering.
    converge_schedule(user_id, forum["id"])

    # a.owner: core answers for the routed entity against the AUTHENTICATED
    # caller. owned() resolved through mochi.entity.get, and an anonymous request
    # to a public action runs as the entity owner - so a stranger reading this
    # public route was told they owned it.
    is_owner = a.owner

    member = None
    if a.user:
        member = mochi.db.row("select * from members where forum=? and id=?", forum["id"], a.user.identity.id)

    # Check access levels for UI permissions (is_owner already set above).
    # can_manage follows the forum view: only where we hold the forum as owner.
    can_manage = False
    can_moderate = moderating(a, forum)
    if is_owner:
        can_vote = check_access(a, forum["id"], "vote")
        can_comment = check_access(a, forum["id"], "comment")
        can_manage = check_access(a, forum["id"], "manage")
        # Check restrictions for vote/comment (banned users can't do either, muted can vote)
        if user_id:
            if can_vote and check_restriction(forum["id"], user_id, "vote"):
                can_vote = False
            if can_comment and check_restriction(forum["id"], user_id, "comment"):
                can_comment = False
    elif is_community(forum):
        # The thread is read from the community's server as it is opened.
        if not listed:
            community_comments_refresh(forum, post, user_id)
        can_vote = community_posting(forum)
        can_comment = can_vote
    else:
        can_vote = False
        can_comment = False
        # Only ask the owner for a real authenticated caller: for an anonymous
        # request core substitutes the entity owner as the effective user, so
        # the request would carry the local subscriber's identity and return
        # THEIR permissions, including a moderator's view.
        if user_id:
            permissions = forum_permissions(user_id, forum["id"])
            can_vote = permissions.get("vote", False)
            can_comment = permissions.get("comment", False)

    # Non-moderators may only view an approved post, or their own PENDING post;
    # removed/shadowbanned and others' pending posts are hidden. Without this an
    # anonymous caller on a public forum (who runs as the ambient owner and so
    # loads the post from the owner's full DB) could read a removed post by id.
    if not can_moderate and not (post["status"] == "approved" or (user_id and post["member"] == user_id and status_seen(post) == "pending")):
        a.error.label(404, "errors.post_not_found")
        return
    post = reader_row(post, can_moderate)

    # Get user's vote on post
    user_post_vote = ""
    if a.user:
        vote_row = mochi.db.row("select vote from votes where post=? and comment='' and voter=?", post_id, a.user.identity.id)
        if vote_row:
            user_post_vote = vote_row["vote"]

    # Fetch every visible comment for the post in one query, then assemble the
    # tree in memory. Votes and attachments are batched too, so a thread of any
    # depth costs a fixed handful of queries instead of one per comment.
    if listed:
        all_comments = []
    elif can_moderate:
        all_comments = mochi.db.rows("select * from comments where forum=? and post=? order by created desc",
            forum["id"], post_id) or []
    else:
        all_comments = mochi.db.rows("select * from comments where forum=? and post=? and " + SEEN + " order by created desc",
            forum["id"], post_id, user_id or "") or []
    all_comments = [reader_row(c, can_moderate) for c in all_comments]

    comment_votes = {}
    if a.user:
        for v in mochi.db.rows("select comment, vote from votes where post=? and comment!='' and voter=?", post_id, a.user.identity.id) or []:
            comment_votes[v["comment"]] = v["vote"]
    all_comments = unblocked(a, all_comments)
    comment_attachments = attachment_list_many([c["id"] for c in all_comments], forum["id"], kind="comment")

    children = {}
    for c in all_comments:
        children.setdefault(c["parent"], []).append(c)

    def get_comments(parent_id, depth):
        if depth > 100:  # Prevent infinite recursion
            return []
        out = []
        for c in children.get(parent_id, []):
            c["children"] = get_comments(c["id"], depth + 1)
            c["attachments"] = comment_attachments.get(c["id"], [])
            c["attachment_name"] = comment_anchor_name(c)
            c["attachment_caption"] = comment_anchor_caption(c)
            c["can_vote"] = can_vote
            c["can_comment"] = can_comment
            c["user_vote"] = comment_votes.get(c["id"], "")
            out.append(c)
        return out

    post["user_vote"] = user_post_vote
    # The other forums a link is in are the reader's own holdings, so only a
    # signed-in reader, who runs with their own storage, is shown them. An
    # anonymous one runs with the owner's, whose private forums and
    # subscriptions they would list.
    post["crossposts"] = crossposts(post) if a.user else []
    if forum.get("sensitive"):
        post["sensitive"] = 1
    post["body_markdown"] = mochi.text.markdown(post["body"])
    # Metadata is stored locally on fan-out; bytes pull on demand at serve. The
    # old fetch-from-owner metadata fallback is obsolete.
    post["attachments"] = attachment_list(post_id, forum["id"])
    post["tags"] = enrich_tags(mochi.db.rows("select id, label, qid, source, relevance from tags where object=?", post_id) or [], get_interest_map(a))

    if listed:
        post["comments"] = enrich_posts_batch([post], user_id, can_moderate)[0].get(post_id, 0)

    comments = get_comments("", 0)

    # Render banner markdown to HTML
    banner = forum.get("banner", "")
    if banner:
        forum["banner_html"] = mochi.text.markdown(banner)

    data = {
        "forum": destination_set(a, strip_forum_config(forum, a.user != None)),
        "post": post,
        "comments": comments,
        "member": member,
        "can_vote": can_vote,
        "can_comment": can_comment,
        "can_manage": can_manage,
        "can_moderate": can_moderate
    }
    # Only for a signed-in reader: an anonymous one runs as the owner, whose
    # follows are theirs alone.
    if a.user:
        data["following"] = mochi.db.exists("select post from follows where forum=? and post=?", forum["id"], post_id)
    return {"data": data}

# Edit a post
# post_edit applies the user's edit to a post: title and body validated; link
# None to leave it, "" to clear it, else the new link; sensitive and language
# None to leave them; order None to leave the attachments, else the final
# order of existing ids and "new:N" uploads ([] drops them all); captions keyed
# by attachment id or "new:N". save(object) keeps the request's uploads and
# answers their rows. Answers (result, None) or (None, failure).
# mentions is the ids the writer picked as mentioned in the edited text
# (mention_ids): they replace the stored list; None, from a client that sends
# none, leaves it.
def post_edit(forum_input, post_id, user_id, title, body, link, sensitive, language, order, captions, save, mentions=None):
    # An absent order (None) leaves the attachments alone; an empty one drops
    # them.
    forum = get_forum(forum_input)
    # Scope the post lookup to the named forum. Authorization below checks access
    # on `forum`, so loading the post by id alone would let a caller who manages
    # forum A route an edit onto a post that belongs to forum B. Matches the
    # forum-scoped lookup in event_post_edit_submit_event.
    post = None
    if forum:
        post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])

    if post and forum and is_community(forum):
        return community_post_edit(forum, post, user_id, title, body, link, sensitive, language, save)

    # Check if we have the post locally
    if post and forum:
        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner processes locally - full edit with attachments
            is_author = user_id == post["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_edit_this_post")

            # Check if post has been removed
            if post.get("status") == "removed":
                return None, (403, "errors.this_post_has_been_removed")

            now = mochi.time.now()

            # Handle attachment changes, as a comment's edit does
            attachments_edit(post_id, forum["id"], "object", order, save)
            # Comments anchored to a removed image keep their text and become
            # plain comments; a remark is not deleted with the photo it was
            # about.
            comment_anchors_prune(post_id, forum["id"])

            # Caption edits on attachments the post already holds. Bound to
            # this post's own rows, so an id from another post cannot be
            # annotated through this route.
            for att in attachment_list(post_id, forum["id"]):
                if att["id"] in captions and captions[att["id"]] != att.get("caption", ""):
                    attachment_update(att["id"], captions[att["id"]], att.get("description", ""))  # attachment-ok: the post's own rows, for an edit allowed above

            sensitive = post.get("sensitive", 0) if sensitive == None else sensitive
            language = post.get("language", "") if language == None else language
            mochi.db.execute("update posts set title=?, body=?, sensitive=?, language=?, updated=?, edited=? where id=?",
                title, body, sensitive, language, now, now, post_id)
            kept = mention_update("post", post_id, forum["id"], body, mentions)
            card = post_link_apply(post_id, link)
            mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
            group_publish_edit(forum, user_id, "post", {"remote": post.get("remote", ""), "title": title, "body": body, "url": card[0] if card else post.get("url", "")})

            post_data = link_fields({
                "id": post_id,
                "title": title,
                "body": body,
                "edited": now,
                "sensitive": sensitive,
                "language": language,
            }, card)
            if kept != None:
                post_data["mentions"] = kept
            post_data["attachments"] = attachment_list(post_id, forum["id"])
            broadcast_event(forum["id"], "post/edit", post_data, user_id)
            mochi.db.commit.fire("posts", "update", post_id)
            mentions_edited(forum, post, post_id, "", user_id, body, mentions)

            # Re-tag with AI if enabled
            if forum.get("ai_mode", ""):
                mochi.db.execute("delete from tags where object=? and source='ai'", post_id)
                ai_entities_cancel(post_id)
                mochi.schedule.after("schedule_ai_tag", {"forum": forum["id"], "post": post_id}, 0)
        else:
            # Subscriber - must be author or have manage access to edit
            is_author = user_id == post["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_edit_this_post")

            now = mochi.time.now()

            # Caption edits keyed by attachment id, resolved against this
            # post's rows and forwarded for the owner to apply the same way it
            # applies the order.
            caption_edits = {}
            for att in attachment_list(post_id, forum["id"]):
                if att["id"] in captions and captions[att["id"]] != att.get("caption", ""):
                    caption_edits[att["id"]] = captions[att["id"]]

            # The uploads and the order, applied here at once for optimistic
            # UI and forwarded for the owner, as a comment's edit does. An
            # absent order is not a request to remove everything, so neither
            # field is forwarded - the owner leaves its copies alone too.
            fields = attachments_submit(post_id, forum["id"], "object", order, save)

            group_publish_edit(forum, user_id, "post", {"remote": post.get("remote", ""), "title": title, "body": body, "url": link if link != None else post.get("url", "")})

            # Send edit request to forum owner with attachment metadata
            submit_data = link_fields({"id": post_id, "title": title, "body": body}, link_card(link) if link != None else None)
            if sensitive != None:
                submit_data["sensitive"] = sensitive
            if language != None:
                submit_data["language"] = language
            submit_data.update(fields)
            if caption_edits:
                submit_data["captions"] = caption_edits
            if mentions != None:
                submit_data["mentions"] = mentions
            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "post/edit/submit"},
                submit_data
            )

            # Update locally for optimistic UI
            mochi.db.execute("update posts set title=?, body=?, updated=?, edited=? where id=?",
                title, body, now, now, post_id)
            if mentions != None:
                mochi.db.execute("update posts set mentions=? where id=?", mention_stored(mentions), post_id)
            if sensitive != None:
                mochi.db.execute("update posts set sensitive=? where id=?", sensitive, post_id)
            if language != None:
                mochi.db.execute("update posts set language=? where id=?", language, post_id)
            post_link_apply(post_id, link)

            for att_id in caption_edits:
                row = attachment_get(att_id)
                if row:
                    attachment_update(att_id, caption_edits[att_id], row.get("description", ""))  # attachment-ok: caption_edits holds only the post's own rows, for the author or a manager (checked above)

        return {"forum": forum_input, "post": post_id}, None

    # Post not found locally - remote forum edit (no local attachments to handle)
    if not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.forum_not_found")

    # For remote forums, we can still send new attachments. No local rows to
    # resolve the order against: the owner holds them and bounds it. An
    # absent order is not sent, so a text edit leaves the owner's attachments
    # as they are.
    submit_data = link_fields({"id": post_id, "title": title, "body": body}, link_card(link) if link != None else None)
    submit_data.update(attachments_submit(post_id, "", "object", order, save, held=False))
    # Caption edits on existing attachments go to the owner unresolved: no
    # local rows exist here to diff against, and the owner bounds them to the
    # post the same way it bounds the order.
    caption_edits = {}
    for key in captions:
        if not key.startswith("new:"):
            caption_edits[key] = captions[key]
    if caption_edits:
        submit_data["captions"] = caption_edits
    if mentions != None:
        submit_data["mentions"] = mentions
    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "post/edit/submit"},
        submit_data
    )

    return {"forum": forum_input, "post": post_id}, None

def action_post_edit(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    title = a.input("title")
    if not mochi.text.valid(title, "name"):
        a.error.label(400, "errors.invalid_title")
        return

    body = a.input("body")
    if not mochi.text.valid(body, "text"):
        a.error.label(400, "errors.invalid_body")
        return

    # Optional caption edits: a JSON object keyed by attachment id or "new:N"
    # placeholder. Applied only to rows the edited post holds.
    captions = {}
    captions_raw = a.input("captions")
    if captions_raw:
        decoded = json.decode(captions_raw, None)
        if type(decoded) != "dict" or len(decoded) > 100:
            a.error.label(400, "errors.invalid_body")
            return
        for key in decoded:
            caption = str(decoded[key])
            if len(caption) > 1000:
                a.error.label(400, "errors.invalid_body")
                return
            captions[key] = caption

    # The post's link: absent leaves it, empty clears it, else it changes.
    link = post_link_input(a)
    if link == False:
        a.error.label(400, "errors.invalid_link")
        return
    # The post's marks: None where the form leaves one alone (phase 21).
    sensitive, language = post_marks(a)

    # The attachments' final order, a JSON array; absent leaves them alone.
    order_json = a.input("order")
    order = (json.decode(order_json, None) or []) if order_json else None

    save = lambda object: attachment_save(a, object, captions=resolve_attachment_captions(order or [], captions))
    result, failure = post_edit(a.input("forum"), a.input("post"), a.user.identity.id, title, body, link, sensitive, language, order, captions, save, mention_ids(a.input("mentions")))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Delete a post
# post_delete deletes a post the user wrote or manages: here and for the
# members on a forum we own, else asked of its owner. Answers (result, None) or
# (None, failure).
def post_delete(forum_input, post_id, user_id):
    forum = get_forum(forum_input)
    # Scope the post lookup to the named forum so a caller who manages forum A
    # cannot route a delete onto a post that belongs to forum B. Matches the
    # forum-scoped lookup in event_post_delete_submit_event.
    post = None
    if forum:
        post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])

    if post and forum and is_community(forum):
        return community_post_delete(forum, post, user_id)

    # Check if we have the post locally
    if post and forum:
        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner processes locally
            is_author = user_id == post["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_delete_this_post")

            group_publish_delete(forum, post.get("remote", ""))
            post_purge(forum["id"], post_id, user_id)
            broadcast_event(forum["id"], "post/delete", {"id": post_id}, user_id)
        else:
            # Subscriber - must be author or have manage access to delete
            is_author = user_id == post["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_delete_this_post")

            group_publish_delete(forum, post.get("remote", ""))

            # Send delete request to forum owner
            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "post/delete/submit"},
                {"id": post_id}
            )

            # Delete locally for optimistic UI
            post_purge(forum["id"], post_id, user_id)

        return {"forum": forum_input}, None

    # Post not found locally - send delete to remote forum
    if not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.forum_not_found")

    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "post/delete/submit"},
        {"id": post_id}
    )

    return {"forum": forum_input}, None

def action_post_delete(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_delete(a.input("forum"), a.input("post"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# The most people a post or comment names as mentioned.
MENTIONS_MAXIMUM = 50

# mention_ids(value) -> the people a post or comment names as mentioned: the
# client's `mentions`, a JSON array in a form field or a list in an event,
# kept to entity ids, each once, at most MENTIONS_MAXIMUM. None when none was
# sent, as from a client or server that predates it, whose text is then
# matched by name (mention_named) for one release.
def mention_ids(value):
    if value == None or value == "":
        return None
    if type(value) == "string":
        value = json.decode(value, None)
    if type(value) not in ("list", "tuple"):
        return None
    ids = []
    for id in value:
        if len(ids) >= MENTIONS_MAXIMUM:
            break
        if type(id) == "string" and mochi.text.valid(id, "entity") and id not in ids:
            ids.append(id)
    return ids

# mention_stored(ids) -> a row's mentions column for mention_ids' answer: the
# JSON list, or '' where the writer's client sent none.
def mention_stored(ids):
    return json.encode(ids) if ids != None else ""

# mention_kept(forum_id, body, ids) -> mention_ids' answer cut to the ids
# whose person the text names (mention_named, by the name people_names gives
# them); None stays None. The forum's owner stores only these and sends its
# members only these, so a list names no one the text does not, and every
# reader of the column - the notices, an approval, the Lemmy interface's
# listing - agrees with the text.
def mention_kept(forum_id, body, ids):
    if ids == None:
        return None
    names = people_names(forum_id, ids) if ids else {}
    return [id for id in ids if mention_named(body, names.get(id))]

# mention_update(kind, id, forum_id, body, mentions) -> the ids the owner's
# edit of a post or comment leaves it mentioning, written to its column: the
# edit's ids, or, where its client sent none, those the row held, each cut to
# the people the new text names (mention_kept). None where it holds none.
def mention_update(kind, id, forum_id, body, mentions):
    if mentions == None:
        if kind == "post":
            row = mochi.db.row("select mentions from posts where id=?", id)
        else:
            row = mochi.db.row("select mentions from comments where id=?", id)
        mentions = mention_ids(row["mentions"]) if row else None
        if mentions == None:
            return None
    kept = mention_kept(forum_id, body, mentions)
    if kind == "post":
        mochi.db.execute("update posts set mentions=? where id=?", mention_stored(kept), id)
    else:
        mochi.db.execute("update comments set mentions=? where id=?", mention_stored(kept), id)
    return kept

# mention_token(name) -> the @[Name] token a composer writes for a person, a
# backslash and a ] in the name each escaped with a backslash, as lib/web's
# mentionToken writes it.
def mention_token(name):
    return "@[" + name.replace("\\", "\\\\").replace("]", "\\]") + "]"

# mention_named(body, name) -> whether body mentions a person by name: the
# escaped token, or the raw one a client from before escaping wrote.
def mention_named(body, name):
    if not name:
        return False
    text = (body or "").lower()
    return mention_token(name).lower() in text or ("@[" + name + "]").lower() in text

# mention_reaches(member, name, body, mentions) -> whether a post or comment
# mentions the member: its text names them, and where its writer's ids came
# (a list, or a row's stored column) they are among them. The ids choose
# between people of one name; they never mention anyone the text does not.
def mention_reaches(member, name, body, mentions):
    if not mention_named(body, name):
        return False
    ids = mention_ids(mentions) if type(mentions) == "string" else mentions
    return ids == None or member in ids

def notify_mentions(forum_id, post_id, body, author_id, author_name, comment="", mentions=None, before=None):
    """Notify only the @mentioned forum members via P2P. `comment` is the
    mentioning comment, empty for the post itself. Those the text names are
    told (mention_reaches); `mentions` is the ids the writer picked (a list,
    or a row's stored column): when given, of those only the members it
    holds, so two people of one name are told apart. `before` is, for an edit, the
    text and stored mentions column as they stood (mention_before): a member
    the edit mentions is told only when it did not mention them before."""
    members = mochi.db.rows(
        "select id, name from members where forum=? and id!=?",
        forum_id, author_id)
    if not members:
        return
    post = mochi.db.row("select title from posts where id=?", post_id)
    post_title = (post.get("title") or "") if post else ""
    excerpt = text_cut_plain(body.strip(), 80)
    fp = forum_fingerprint(forum_id)
    url = "/forums/" + fp if fp else "/forums"
    for m in members:
        if not mention_reaches(m["id"], m.get("name"), body, mentions):
            continue
        if before != None and mention_before(m["id"], m.get("name"), before, mentions):
            continue
        mochi.message.send(
            {"from": forum_id, "to": m["id"], "service": "forums", "event": "mention/notify"},
            {"post": post_id, "comment": comment, "title": post_title, "excerpt": excerpt, "author": author_name, "url": url}
        )

# mention_before(member, name, before, mentions) -> whether the text an edit
# replaced already mentioned the member, so the edit does not tell them again.
# before is {"body", "mentions"}: the old text and the row's stored column.
# The stored ids decide where its writer's client sent some, else the old
# text's names; an edit whose client sends no ids (mentions None) is matched
# by name, so a name the old text held counts as mentioned before as well.
def mention_before(member, name, before, mentions):
    if mention_reaches(member, name, before.get("body", ""), before.get("mentions", "")):
        return True
    return mention_ids(mentions) == None and mention_named(before.get("body", ""), name)

# mentions_edited(forum, row, post_id, comment_id, editor, body, mentions)
# tells the members an edit of a post or comment (row, as it stood before the
# edit) newly mentions, as notify_mentions tells those a new one mentions: by
# the edit's ids where its client sent some, else by name. A post or comment
# still held for approval tells no one; its approval tells everyone it then
# mentions.
def mentions_edited(forum, row, post_id, comment_id, editor, body, mentions):
    if row.get("status") != "approved" or not body:
        return
    name = people_names(forum["id"], [editor]).get(editor) or (row.get("name", "") if editor == row.get("member") else "")
    notify_mentions(forum["id"], post_id, body, editor, name, comment_id, mentions,
        {"body": row.get("body", ""), "mentions": row.get("mentions", "")})

# comment_create writes the user's comment, its body validated, on a post or
# in reply to parent_id: through their account in a community, on a forum we
# own, or submitted to the owner of one we subscribe to or do not hold.
# attachment optionally names one of the post's attachments the comment is
# about. save(object) keeps the request's attachments and answers their rows.
# mentions is the ids the writer picked as mentioned (mention_ids), None from a
# client that sends none. given is the id the user's client chose for the
# comment (identifier), None for one to be minted. Answers (result, None) or
# (None, failure).
def comment_create(forum_input, post_id, parent_id, user_id, user_name, body, save, attachment="", mentions=None, given=None):
    forum = get_forum(forum_input)
    id = identifier(given)
    chosen = id == given

    # The comment sent again under the id its writer's client chose, as in
    # post_create: answered as the first was once it has made the comment,
    # told to wait while the first is under way, or refused where anything
    # else holds the id.
    held = comment_held(forum, forum_input, id, post_id, user_id, chosen)
    if held:
        return held
    if not chosen:
        return comment_make(forum, forum_input, id, post_id, parent_id, user_id, user_name, body, save, attachment, mentions)
    if not creating_start(id):
        return None, (409, "errors.still_sending")
    held = comment_held(forum, forum_input, id, post_id, user_id, chosen)
    if held:
        return held
    return comment_make(forum, forum_input, id, post_id, parent_id, user_id, user_name, body, save, attachment, mentions)

# comment_held(forum, forum_input, id, post_id, user_id, chosen) is post_held
# for a comment on post_id.
def comment_held(forum, forum_input, id, post_id, user_id, chosen):
    if not identifier_held(id):
        return None
    place = forum["id"] if forum else forum_input
    if chosen and comment_repeat(id, place, post_id, user_id):
        return {"id": id, "forum": place, "post": post_id}, None
    return None, (409, "errors.duplicate_id")

# comment_make writes the comment comment_create has cleared to be made, under
# id; forum is the forums row forum_input names, None where this server holds
# none. Answers (result, None) or (None, failure).
def comment_make(forum, forum_input, id, post_id, parent_id, user_id, user_name, body, save, attachment, mentions):
    anchor_input = attachment or ""
    now = mochi.time.now()

    if forum and is_community(forum):
        return community_comment_create(forum, post_id, parent_id, user_id, user_name, body, save, id)

    # Check if forum exists locally
    if forum:
        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner processes locally
            if not check_access_user(user_id, forum["id"], "comment"):
                return None, (403, "errors.not_allowed_to_comment")

            # Check for restrictions
            restriction = check_restriction(forum["id"], user_id, "comment")
            if restriction:
                return None, (403, "errors.restriction_" + restriction)

            # Moderator grant, computed once (owner path is local): skips the
            # rate limit and pre-moderation.
            is_moderator = check_access_user(user_id, forum["id"], "moderate")

            # Check rate limit (skip for moderators)
            if not is_moderator:
                if check_rate_limit(forum, user_id, "comment"):
                    return None, (429, "errors.rate_limit_comment")

            post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
            if not post:
                return None, (404, "errors.post_not_found")

            # Check if post is locked
            if post.get("locked"):
                return None, (403, "errors.this_post_is_locked")

            if parent_id and not mochi.db.exists("select id from comments where id=? and post=?", parent_id, post_id):
                return None, (404, "errors.parent_comment_not_found")

            # A named anchor must be one of this post's own attachments; a
            # reference the post does not hold is an error, not a silent drop.
            anchor = comment_anchor(post_id, forum["id"], anchor_input)
            if anchor_input and not anchor:
                return None, (400, "errors.attachment_not_found")

            status = status_initial(forum, user_id, "comment", is_moderator)

            # The files before the row, as for a post (post_make).
            if not kept(id, "comment"):
                save(id)
            creating_race(id, "files")

            mochi.db.execute("replace into comments ( id, forum, post, parent, member, name, body, status, created, attachment, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
                id, forum["id"], post_id, parent_id or "", user_id, user_name, body, status, now, anchor, mention_stored(mention_kept(forum["id"], body, mentions)))
            creating_race(id, "row")

            mochi.db.execute("update posts set updated=? where id=?", now, post_id)
            recount_post_comments(post_id)
            mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])

            # Only broadcast if approved
            if status == "approved":
                # Published first: the record's id is stored on the row the
                # event is built from.
                group_publish_comment(forum, user_id, id, post_id, parent_id or "", body)
                broadcast_event(forum["id"], "comment/create", comment_wire(mochi.db.row("select * from comments where id=?", id)), user_id)
                mochi.db.commit.fire("comments", "insert", id)
                if body:
                    notify_mentions(forum["id"], post_id, body, user_id, user_name, id, mentions)
        else:
            # We're a subscriber - check access with owner first
            access_response = mochi.remote.request(forum["id"], "forums", "access/check", {
                "operations": ["comment"],
                "user": user_id,
            })
            if not access_response.get("comment", False):
                if access_response.get("error"):
                    return None, remote_failure(access_response, 403)
                return None, (403, "errors.not_allowed_to_comment")

            # Save comment attachments locally, before the row (as for a post).
            attachments = kept(id, "comment") or save(id)
            creating_race(id, "files")

            # Send comment to forum owner with attachment metadata. The
            # anchor goes as the raw claim for the OWNER to judge against
            # the post's rows; locally it is only kept if our copy holds it.
            submit_data = {"id": id, "post": post_id, "parent": parent_id or "", "body": body, "attachment": anchor_input}
            if attachments:
                submit_data["attachments"] = [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "rank": att.get("rank", 0), "created": att.get("created", now)} for att in attachments]
            # The people picked as mentioned, for the owner to tell (an owner
            # that predates them ignores the field and matches by name).
            if mentions != None:
                submit_data["mentions"] = mentions

            # Save locally BEFORE announcing (status pending until the owner
            # confirms): the owner pulls attachment bytes back the moment it
            # accepts the submit, and its fetch responder resolves the forum
            # through this row - announced first, the pull can race the insert
            # and find nothing to bind.
            mochi.db.execute("replace into comments ( id, forum, post, parent, member, name, body, status, created, attachment, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ? )",
                id, forum["id"], post_id, parent_id or "", user_id, user_name, body, now, comment_anchor(post_id, forum["id"], anchor_input), mention_stored(mentions))

            remote, address = group_publish_comment(forum, user_id, id, post_id, parent_id or "", body)
            if remote:
                submit_data["remote"] = remote
                submit_data["address"] = address

            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "comment/submit"},
                submit_data
            )

            mochi.db.execute("update posts set updated=? where id=?", now, post_id)
            recount_post_comments(post_id)

        follow(forum["id"], post_id)
        return {"id": id, "forum": forum["id"], "post": post_id}, None

    # Forum not found locally - send to remote forum
    if not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.forum_not_found")

    # Check access with remote forum owner
    access_response = mochi.remote.request(forum_input, "forums", "access/check", {
        "operations": ["comment"],
        "user": user_id,
    })
    if not access_response.get("comment", False):
        if access_response.get("error"):
            return None, remote_failure(access_response, 403)
        return None, (403, "errors.not_allowed_to_comment")

    # Save comment attachments locally, before the row (as for a post).
    attachments = kept(id, "comment") or save(id)
    creating_race(id, "files")

    # Send comment to remote forum owner with attachment metadata; the anchor
    # is the raw claim, judged by the owner who holds the post's rows.
    submit_data = {"id": id, "post": post_id, "parent": parent_id or "", "body": body, "attachment": anchor_input}
    if attachments:
        submit_data["attachments"] = [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "rank": att.get("rank", 0), "created": att.get("created", now)} for att in attachments]
    if mentions != None:
        submit_data["mentions"] = mentions

    # Record the comment locally before announcing, for the same reason the
    # subscribed branch does: the owner's accept-time byte-pull resolves the
    # forum through this row. No forums row exists here, so the All-forums
    # list shows the comment badged as an unknown forum until the
    # subscription lands.
    mochi.db.execute("replace into comments ( id, forum, post, parent, member, name, body, status, created, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ? )",
        id, forum_input, post_id, parent_id or "", user_id, user_name, body, now, mention_stored(mentions))

    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "comment/submit"},
        submit_data
    )

    return {"id": id, "forum": forum_input, "post": post_id}, None

def action_comment_create(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    body = a.input("body")
    if not mochi.text.valid(body, "text"):
        a.error.label(400, "errors.invalid_body")
        return

    # A file that cannot be saved is refused before anything is begun.
    if not attachment_fits(a):
        a.error.label(413, "errors.upload_too_large")
        return

    # An optional anchor: the id of one of the post's attachments this
    # comment is about. Resolved against the post's rows.
    result, failure = comment_create(a.input("forum"), a.input("post"), a.input("parent"), a.user.identity.id, a.user.identity.name, body, lambda object: attachment_save(a, object, kind="comment"), attachment=a.input("attachment") or "", mentions=mention_ids(a.input("mentions")), given=a.input("id"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Edit a comment
# comment_edit applies the user's edit, its body validated, to a comment they
# wrote or manage. order is None to leave the attachments, else their final
# order of existing ids and "new:N" uploads ([] drops them all); save(object)
# keeps the request's uploads. mentions, the ids picked in the edited text
# (mention_ids), replace the stored list; None leaves it. Answers (result,
# None) or (None, failure).
def comment_edit(forum_input, post_id, comment_id, user_id, body, order, save, mentions=None):
    # An absent order (None) leaves the attachments alone; an empty one drops
    # them.
    forum = get_forum(forum_input)
    # Scope the comment lookup to the named forum. Authorization below checks
    # access on `forum`, so loading the comment by id alone would let a caller
    # who manages forum A route an edit onto a comment that belongs to forum B.
    # Matches the forum-scoped lookup in event_comment_edit_submit_event.
    comment = None
    if forum:
        comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])

    if comment and forum and is_community(forum):
        return community_comment_edit(forum, comment, user_id, body)

    # Check if we have the comment locally
    if comment and forum:
        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner processes locally
            is_author = user_id == comment["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_edit_this_comment")

            # Check if comment has been removed
            if comment.get("status") == "removed":
                return None, (403, "errors.this_comment_has_been_removed")

            now = mochi.time.now()

            # Handle attachment changes, as a post's edit does
            attachments_edit(comment_id, forum["id"], "comment", order, save)

            mochi.db.execute("update comments set body=?, edited=? where id=?", body, now, comment_id)
            kept = mention_update("comment", comment_id, forum["id"], body, mentions)
            mochi.db.execute("update posts set updated=? where id=?", now, comment["post"])
            mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
            group_publish_edit(forum, user_id, "comment", {"remote": comment.get("remote", ""), "body": body, "parent": comment.get("parent", ""), "post": comment["post"]})

            comment_data = {
                "id": comment_id,
                "post": comment["post"],
                "body": body,
                "edited": now,
                "attachments": attachments_wire(comment_id, kind="comment"),
            }
            if kept != None:
                comment_data["mentions"] = kept
            broadcast_event(forum["id"], "comment/edit", comment_data, user_id)
            mochi.db.commit.fire("comments", "update", comment_id)
            mentions_edited(forum, comment, comment["post"], comment_id, user_id, body, mentions)
        else:
            # Subscriber - must be author or have manage access to edit
            is_author = user_id == comment["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_edit_this_comment")

            group_publish_edit(forum, user_id, "comment", {"remote": comment.get("remote", ""), "body": body, "parent": comment.get("parent", ""), "post": comment["post"]})

            # The uploads and the order, applied here at once for optimistic
            # UI and sent with the edit for the owner to apply, as a post's
            # edit does.
            submit_data = {"id": comment_id, "body": body}
            submit_data.update(attachments_submit(comment_id, forum["id"], "comment", order, save))
            if mentions != None:
                submit_data["mentions"] = mentions

            # Send edit request to forum owner
            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "comment/edit/submit"},
                submit_data
            )

            # Update locally for optimistic UI
            now = mochi.time.now()
            mochi.db.execute("update comments set body=?, edited=? where id=?", body, now, comment_id)
            if mentions != None:
                mochi.db.execute("update comments set mentions=? where id=?", mention_stored(mentions), comment_id)

        return {"forum": forum_input, "post": post_id, "comment": comment_id}, None

    # Comment not found locally - send edit to remote forum
    if not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.forum_not_found")

    submit_data = {"id": comment_id, "body": body}
    submit_data.update(attachments_submit(comment_id, "", "comment", order, save, held=False))
    if mentions != None:
        submit_data["mentions"] = mentions
    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "comment/edit/submit"},
        submit_data
    )

    return {"forum": forum_input, "post": post_id, "comment": comment_id}, None

def action_comment_edit(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    body = a.input("body")
    if not mochi.text.valid(body, "text"):
        a.error.label(400, "errors.invalid_body")
        return

    # The attachments' final order, a JSON array; absent leaves them alone.
    order_json = a.input("order")
    order = (json.decode(order_json, None) or []) if order_json else None

    result, failure = comment_edit(a.input("forum"), a.input("post"), a.input("comment"), a.user.identity.id, body, order, lambda object: attachment_save(a, object, kind="comment"), mention_ids(a.input("mentions")))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Delete a comment (and all children)
# comment_delete deletes a comment the user wrote or manages, with its
# replies. Answers (result, None) or (None, failure).
def comment_delete(forum_input, post_id, comment_id, user_id):
    forum = get_forum(forum_input)
    # Scope the comment lookup to the named forum so a caller who manages forum A
    # cannot route a delete onto a comment that belongs to forum B. Matches the
    # forum-scoped lookup in event_comment_delete_submit_event.
    comment = None
    if forum:
        comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])

    if comment and forum and is_community(forum):
        return community_comment_delete(forum, comment, user_id)

    # Check if we have the comment locally
    if comment and forum:
        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner processes locally
            is_author = user_id == comment["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_delete_this_comment")

            group_publish_delete(forum, comment.get("remote", ""))
            comment_ids = comment_purge(forum["id"], comment, user_id)
            broadcast_event(forum["id"], "comment/delete",
                {"ids": comment_ids, "post": comment["post"]}, user_id)
        else:
            # Subscriber - must be author or have manage access to delete
            is_author = user_id == comment["member"]
            is_manager = check_access_user(user_id, forum["id"], "manage")
            if not is_author and not is_manager:
                return None, (403, "errors.not_allowed_to_delete_this_comment")

            group_publish_delete(forum, comment.get("remote", ""))

            # Send delete request to forum owner
            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "comment/delete/submit"},
                {"id": comment_id}
            )

            # Delete locally for optimistic UI. The attachment rows go with
            # their comments: once the comment row is gone, the owner's
            # comment/delete no longer finds it here to clear them.
            comment_purge(forum["id"], comment, user_id)

        return {"forum": forum_input, "post": post_id}, None

    # Comment not found locally - send delete to remote forum
    if not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.forum_not_found")

    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "comment/delete/submit"},
        {"id": comment_id}
    )

    return {"forum": forum_input, "post": post_id}, None

def action_comment_delete(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = comment_delete(a.input("forum"), a.input("post"), a.input("comment"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# MODERATION ACTIONS

# Remove a post (moderator action)
# The moderation helpers below act as the moderator named by user, checked
# for moderate access here or by the forum's owner, and answer (result, None)
# or (None, failure).

# post_remove removes a post, with a reason. A moderator who is not the owner
# asks the owner, and our copy follows at once.
def post_remove(forum_input, post_id, user, reason):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    reason = cap_text(reason)

    # A moderator who is not the owner may not hold the post - held content
    # never fans out - so the owner, who does, decides; a copy we hold
    # follows at once.
    if not owned(forum["id"]):
        if not mochi.text.valid(post_id, "id"):
            return None, (400, "errors.invalid_post_id")
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "post/remove/submit"},
            {"id": post_id, "reason": reason}
        )
        held = mochi.db.row("select id, status from posts where id=? and forum=?", post_id, forum["id"])
        if held:
            post_status_set(forum["id"], held, "removed", user, reason, user)
        group_moderate_item(forum, user, "remove", "post", post_id, reason)
        return {"success": True}, None

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        return None, (404, "errors.post_not_found")

    if post.get("status") == "removed":
        return None, (400, "errors.post_already_removed")

    reason = post_status_set(forum["id"], post, "removed", user, reason, user)

    log_moderation(forum["id"], user, "remove", "post", post_id, post["member"], reason)
    notify_moderation_action(forum["id"], post["member"], "remove", "post", reason, target_id=post_id)

    broadcast_event(forum["id"], "post/remove", {
        "id": post_id,
        "remover": user,
        "reason": reason
    })
    group_moderate_item(forum, user, "remove", "post", post_id, reason)
    return {"success": True}, None

def action_post_remove(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_remove(a.input("forum"), a.input("post"), a.user.identity.id, a.input("reason", ""))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Restore a removed post (moderator action)
def post_restore(forum_input, post_id, user):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        return None, (404, "errors.post_not_found")

    if post.get("status") != "removed":
        return None, (400, "errors.post_is_not_removed")

    is_owner = owned(forum["id"])

    if is_owner:
        post_status_set(forum["id"], post, "approved", sender=user)

        log_moderation(forum["id"], user, "restore", "post", post_id, post["member"], "")

        # Converge the author's own copy: a restore is the one moderation
        # outcome with no notification, so this is their only signal.
        send_status(forum["id"], post["member"], "post", post_id, "approved")

        broadcast_event(forum["id"], "post/restore", {"id": post_id}, user)
    else:
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "post/restore/submit"},
            {"id": post_id}
        )
        post_status_set(forum["id"], post, "approved", sender=user)
        # Approved here before the owner's answer: a pull under way must not
        # prune it as a row its parts never named.
        hold_cancel(forum["id"])

    group_moderate_item(forum, user, "restore", "post", post_id)
    return {"success": True}, None

def action_post_restore(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_restore(a.input("forum"), a.input("post"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Approve a pending post (moderator action)
# post_approval makes a pending post on a forum we own visible: approve it,
# record the moderator's action, fan it out, and run the tail of the create
# path that a pending post skipped - the live update, @mention notifications,
# the owner's activity notification and AI tagging. Shared by the owner's own
# approval and a moderator's post/approve/submit, so the two cannot drift.
def post_approval(forum, post, moderator):
    now = mochi.time.now()
    mochi.db.execute("update posts set status='approved', updated=? where id=?", now, post["id"])
    group_announce_item(forum, "post", post["id"])

    log_moderation(forum["id"], moderator, "approve", "post", post["id"], post["member"], "")
    notify_moderation_action(forum["id"], post["member"], "approve", "post", "", target_id=post["id"])

    # The same event a direct create sends, from the row as it now stands:
    # its link, marks, record and tags with it.
    broadcast_event(forum["id"], "post/create", post_wire(mochi.db.row("select * from posts where id=?", post["id"])))

    mochi.db.commit.fire("posts", "insert", post["id"])
    # The people its writer picked, kept with the row; by name where the
    # writer's client sent none.
    if post["body"]:
        notify_mentions(forum["id"], post["id"], post["body"], post["member"], post["name"], "", post.get("mentions", ""))
    owner = forum_owner(forum["id"])
    if moderator != owner:
        notify_activity(forum, owner, post)
    if forum.get("ai_mode", ""):
        mochi.schedule.after("schedule_ai_tag", {"forum": forum["id"], "post": post["id"]}, 0)

# comment_approval is post_approval for a pending comment.
def comment_approval(forum, comment, moderator):
    now = mochi.time.now()
    mochi.db.execute("update comments set status='approved' where id=?", comment["id"])
    group_announce_item(forum, "comment", comment["id"])
    mochi.db.execute("update posts set updated=? where id=?", now, comment["post"])

    log_moderation(forum["id"], moderator, "approve", "comment", comment["id"], comment["member"], "")
    notify_moderation_action(forum["id"], comment["member"], "approve", "comment", "", target_id=comment["id"])

    broadcast_event(forum["id"], "comment/create", comment_wire(mochi.db.row("select * from comments where id=?", comment["id"])))

    mochi.db.commit.fire("comments", "insert", comment["id"])
    if comment["body"]:
        notify_mentions(forum["id"], comment["post"], comment["body"], comment["member"], comment["name"], comment["id"], comment.get("mentions", ""))
    owner = forum_owner(forum["id"])
    post = mochi.db.row("select id, member, name, title, body, mentions from posts where id=? and forum=?", comment["post"], forum["id"])
    if moderator != owner and post:
        notify_activity(forum, owner, post, comment)

# post_approve approves a pending post. A moderator who is not the owner asks
# the owner, and our copy follows at once.
def post_approve(forum_input, post_id, user):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    # A moderator who is not the owner may not hold the post - held content
    # never fans out - so the owner, who does, decides; a copy we hold
    # follows at once.
    if not owned(forum["id"]):
        if not mochi.text.valid(post_id, "id"):
            return None, (400, "errors.invalid_post_id")
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "post/approve/submit"},
            {"id": post_id}
        )
        mochi.db.execute("update posts set status='approved' where id=? and forum=? and status='pending'", post_id, forum["id"])
        # Approved here before the owner's answer: a pull under way must not
        # prune it as a row its parts never named.
        hold_cancel(forum["id"])
        return {"success": True}, None

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        return None, (404, "errors.post_not_found")

    if post.get("status") != "pending":
        return None, (400, "errors.post_is_not_pending")

    post_approval(forum, post, user)
    return {"success": True}, None

def action_post_approve(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_approve(a.input("forum"), a.input("post"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Lock a post (prevent new comments), or unlock it (allow them again)
def post_lock(forum_input, post_id, user, locked):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        return None, (404, "errors.post_not_found")

    if locked and post.get("locked"):
        return None, (400, "errors.post_already_locked")
    if not locked and not post.get("locked"):
        return None, (400, "errors.post_is_not_locked")

    action = "lock" if locked else "unlock"
    is_owner = owned(forum["id"])

    if is_owner:
        now = mochi.time.now()
        mochi.db.execute("update posts set locked=?, updated=? where id=?", 1 if locked else 0, now, post_id)
        log_moderation(forum["id"], user, action, "post", post_id, post["member"], "")
        broadcast_event(forum["id"], "post/lock", {"id": post_id, "locked": locked})
        broadcast_websocket(forum["id"], {"type": "post/lock", "forum": forum["id"], "post": post_id, "locked": locked, "sender": user})
    else:
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "post/" + action + "/submit"},
            {"id": post_id}
        )
        mochi.db.execute("update posts set locked=? where id=?", 1 if locked else 0, post_id)

    group_moderate_item(forum, user, action, "post", post_id)
    return {"success": True}, None

def action_post_lock(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_lock(a.input("forum"), a.input("post"), a.user.identity.id, True)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

def action_post_unlock(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_lock(a.input("forum"), a.input("post"), a.user.identity.id, False)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Pin a post (sticky to top), or unpin it
def post_pin(forum_input, post_id, user, pinned):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        return None, (404, "errors.post_not_found")

    if pinned and post.get("pinned"):
        return None, (400, "errors.post_already_pinned")
    if not pinned and not post.get("pinned"):
        return None, (400, "errors.post_is_not_pinned")

    action = "pin" if pinned else "unpin"
    is_owner = owned(forum["id"])

    if is_owner:
        mochi.db.execute("update posts set pinned=? where id=?", 1 if pinned else 0, post_id)
        log_moderation(forum["id"], user, action, "post", post_id, post["member"], "")
        broadcast_event(forum["id"], "post/pin", {"id": post_id, "pinned": pinned})
        broadcast_websocket(forum["id"], {"type": "post/pin", "forum": forum["id"], "post": post_id, "pinned": pinned, "sender": user})
    else:
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "post/" + action + "/submit"},
            {"id": post_id}
        )
        mochi.db.execute("update posts set pinned=? where id=?", 1 if pinned else 0, post_id)

    group_moderate_item(forum, user, action, "post", post_id)
    return {"success": True}, None

def action_post_pin(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_pin(a.input("forum"), a.input("post"), a.user.identity.id, True)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

def action_post_unpin(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_pin(a.input("forum"), a.input("post"), a.user.identity.id, False)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Remove a comment (moderator action)
def comment_remove(forum_input, comment_id, user, reason):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    reason = cap_text(reason)

    # A moderator who is not the owner may not hold the comment - held content
    # never fans out - so the owner, who does, decides; a copy we hold
    # follows at once.
    if not owned(forum["id"]):
        if not mochi.text.valid(comment_id, "id"):
            return None, (400, "errors.invalid_id")
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "comment/remove/submit"},
            {"id": comment_id, "reason": reason}
        )
        held = mochi.db.row("select id, post, status from comments where id=? and forum=?", comment_id, forum["id"])
        if held:
            comment_status_set(forum["id"], held, "removed", user, reason, user)
        group_moderate_item(forum, user, "remove", "comment", comment_id, reason)
        return {"success": True}, None

    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment:
        return None, (404, "errors.comment_not_found")

    if comment.get("status") == "removed":
        return None, (400, "errors.comment_already_removed")

    reason = comment_status_set(forum["id"], comment, "removed", user, reason, user)

    log_moderation(forum["id"], user, "remove", "comment", comment_id, comment["member"], reason)
    notify_moderation_action(forum["id"], comment["member"], "remove", "comment", reason, target_id=comment_id)

    broadcast_event(forum["id"], "comment/remove", {
        "id": comment_id,
        "post": comment["post"],
        "remover": user,
        "reason": reason
    })
    group_moderate_item(forum, user, "remove", "comment", comment_id, reason)
    return {"success": True}, None

def action_comment_remove(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = comment_remove(a.input("forum"), a.input("comment"), a.user.identity.id, a.input("reason", ""))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Restore a removed comment (moderator action)
def comment_restore(forum_input, comment_id, user):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment:
        return None, (404, "errors.comment_not_found")

    if comment.get("status") != "removed":
        return None, (400, "errors.comment_is_not_removed")

    is_owner = owned(forum["id"])

    if is_owner:
        comment_status_set(forum["id"], comment, "approved", sender=user)

        log_moderation(forum["id"], user, "restore", "comment", comment_id, comment["member"], "")

        # Converge the author's own copy: a restore is the one moderation
        # outcome with no notification, so this is their only signal.
        send_status(forum["id"], comment["member"], "comment", comment_id, "approved")

        broadcast_event(forum["id"], "comment/restore", {"id": comment_id, "post": comment["post"]}, user)
    else:
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "comment/restore/submit"},
            {"id": comment_id}
        )
        comment_status_set(forum["id"], comment, "approved", sender=user)
        # Approved here before the owner's answer: a pull under way must not
        # prune it as a row its parts never named.
        hold_cancel(forum["id"])

    group_moderate_item(forum, user, "restore", "comment", comment_id)
    return {"success": True}, None

def action_comment_restore(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = comment_restore(a.input("forum"), a.input("comment"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Approve a pending comment (moderator action)
def comment_approve(forum_input, comment_id, user):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    # A moderator who is not the owner may not hold the comment - held content
    # never fans out - so the owner, who does, decides; a copy we hold
    # follows at once.
    if not owned(forum["id"]):
        if not mochi.text.valid(comment_id, "id"):
            return None, (400, "errors.invalid_id")
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "comment/approve/submit"},
            {"id": comment_id}
        )
        mochi.db.execute("update comments set status='approved' where id=? and forum=? and status='pending'", comment_id, forum["id"])
        # Approved here before the owner's answer: a pull under way must not
        # prune it as a row its parts never named.
        hold_cancel(forum["id"])
        return {"success": True}, None

    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment:
        return None, (404, "errors.comment_not_found")

    if comment.get("status") != "pending":
        return None, (400, "errors.comment_is_not_pending")

    comment_approval(forum, comment, user)
    return {"success": True}, None

def action_comment_approve(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = comment_approve(a.input("forum"), a.input("comment"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# RESTRICTION ACTIONS

# Restrict a user from a forum (mute/ban/shadowban)
# restrict restricts target_user as kind - muted, banned or shadowban - with a
# reason, for duration seconds as a string or None for good.
def restrict(forum_input, user, target_user, kind, reason, duration):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    if not restriction_target(target_user):
        return None, (400, "errors.invalid_user")

    if kind not in ["muted", "banned", "shadowban"]:
        return None, (400, "errors.invalid_restriction_type")

    reason = cap_text(reason)
    expires = None
    if duration:
        if not mochi.text.valid(duration, "natural"):
            return None, (400, "errors.invalid_duration")
        expires = mochi.time.now() + int(duration)

    if owned(forum["id"]):
        failure = restriction_set(forum, user, target_user, kind, reason, expires)
    else:
        # Asked of the owner, who holds the rules a target is judged by and
        # answers any refusal.
        response = mochi.remote.request(forum["id"], "forums", "restrict/submit", {"user": target_user, "type": kind, "reason": reason, "expires": expires})
        failure = remote_failure(response, 403) if response.get("error") else None
    if failure:
        return None, failure

    if kind == "banned":
        group_moderate_user(forum, user, "restrict", target_user, reason, expires)
    return {"success": True}, None

# restriction_set(forum, actor, target, kind, reason, expires) restricts a
# person in a forum we own as a moderator and tells the members, or answers
# why not as a failure: the target is the forum's owner, or a moderator and
# the actor not the owner. A moderator could otherwise stop the owner posting
# in their own forum, or have the owner's posts stored removed. The target is
# told of a ban or a mute; a shadowban is never told them. The owner's own
# restriction and a moderator's over P2P both run it.
def restriction_set(forum, actor, target, kind, reason, expires):
    reason = reason_clean(reason)
    owner = forum_owner(forum["id"])
    if target == owner or (actor != owner and check_event_access(target, forum["id"], "moderate")):
        return (403, "errors.restriction_moderator")
    mochi.db.execute(
        "replace into restrictions (forum, user, type, reason, moderator, expires, created) values (?, ?, ?, ?, ?, ?, ?)",
        forum["id"], target, kind, reason, actor, expires, mochi.time.now())
    if kind == "banned":
        group_follow_drop(forum, target)

    log_moderation(forum["id"], actor, "restrict", "user", target, None, reason)
    if kind != "shadowban":
        notify_moderation_action(forum["id"], target, "restrict", kind, reason, target_id=target)

    broadcast_event(forum["id"], "user/restrict", {
        "user": target,
        "type": kind,
        "expires": expires
    })
    return None

def action_restrict(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    # duration is in seconds, None for permanent
    result, failure = restrict(a.input("forum"), a.user.identity.id, a.input("user"), a.input("type"), a.input("reason", ""), a.input("duration"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Remove a restriction from a user
def unrestrict(forum_input, user, target_user):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    if not restriction_target(target_user):
        return None, (400, "errors.invalid_user")

    restriction = mochi.db.row("select * from restrictions where forum=? and user=?", forum["id"], target_user)
    if not restriction:
        return None, (404, "errors.restriction_not_found")

    is_owner = owned(forum["id"])

    if is_owner:
        mochi.db.execute("delete from restrictions where forum=? and user=?", forum["id"], target_user)

        log_moderation(forum["id"], user, "unrestrict", "user", target_user, None, "")
        # A shadowban was never told its target, nor is its end.
        if restriction["type"] != "shadowban":
            notify_moderation_action(forum["id"], target_user, "unrestrict", "", "", target_id=target_user)

        broadcast_event(forum["id"], "user/unrestrict", {"user": target_user})
    else:
        mochi.message.send(
            {"from": user, "to": forum["id"], "service": "forums", "event": "unrestrict/submit"},
            {"user": target_user}
        )

    group_moderate_user(forum, user, "unrestrict", target_user)
    return {"success": True}, None

def action_unrestrict(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = unrestrict(a.input("forum"), a.user.identity.id, a.input("user"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# List restrictions for a forum
# The owner-side restrictions payload for a forum this host owns: every
# restriction with user and moderator names resolved in one query. Shared by the
# HTTP owner path and the delegated-moderator P2P path.
def moderation_restrictions_data(forum):
    restrictions = mochi.db.rows("select * from restrictions where forum=? order by created desc", forum["id"])
    return {"restrictions": restrictions_named(forum["id"], restrictions)}

# restrictions_named gives each restriction its user's and moderator's names.
def restrictions_named(forum_id, restrictions):
    names = people_names(forum_id, [r["user"] for r in restrictions] + [r["moderator"] for r in restrictions])
    for r in restrictions:
        if r["user"] in names:
            r["name"] = names[r["user"]]
        if r["moderator"] in names:
            r["moderator_name"] = names[r["moderator"]]
    return restrictions


# moderation_restrictions lists a forum's restrictions for a moderator, from
# its owner where the forum is not ours.
def moderation_restrictions(forum_input, user):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    # If we don't own the forum, proxy request to owner via P2P event, part by
    # part. A list that stopped short is refused rather than shown short.
    if not owned(forum["id"]):
        response, lists, complete = part_gather(forum["id"], "restrictions", {}, None, RESTRICTION_SPECS, ["restrictions"], development("views/time", VIEW_TIME))
        if response.get("error"):
            return None, remote_failure(response, 403)
        if lists == None:
            return remote_clean(response, forum["id"]), None
        if not complete:
            return None, (502, "errors.remote")
        restrictions = [r for r in remote_clean(lists["restrictions"], forum["id"]) if type(r) == "dict"]
        return {"restrictions": sorted(restrictions, key=lambda r: number(r.get("created")), reverse=True)}, None

    return moderation_restrictions_data(forum), None

def action_restrictions(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = moderation_restrictions(a.input("forum"), a.user.identity.id)
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# REPORTING ACTIONS

# The reasons a report gives.
REPORT_REASONS = ["spam", "harassment", "hate", "violence", "misinformation", "offtopic", "other"]

# The most reports one reporter files in a forum in an hour.
REPORT_LIMIT = 5

# The most reports the people of one server on another network file in a
# forum in an hour while none of them is its member: such a server may mint
# people without end.
REPORT_SERVER_LIMIT = 20

# The most items one report from another network is taken for.
REPORT_ITEMS = 10

# report_take(forum, reporter, kind, target, reason, details, name) files a
# report of a post or comment (kind) of a forum we own and tells its
# moderators, as name, or answers why not as a failure: the item is not held,
# it is the reporter's own, a report of theirs on it is still pending, or they
# have filed REPORT_LIMIT in the hour. Every report taken runs it - the
# owner's own, a member's over P2P, one from another network - so each is held
# to the same rules where the reports are kept.
def report_take(forum, reporter, kind, target, reason, details, name):
    table = "posts" if kind == "post" else "comments"
    item = mochi.db.row("select member from " + table + " where id=? and forum=?", target, forum["id"])
    if not item:
        return (404, "errors." + kind + "_not_found")
    if item["member"] == reporter:
        return (400, "errors.cannot_report_your_own_content")
    if mochi.db.exists("select 1 from reports where forum=? and type=? and target=? and reporter=? and status='pending'", forum["id"], kind, target, reporter):
        return (400, "errors.you_have_already_reported_this_" + kind)
    now = mochi.time.now()
    filed = mochi.db.row("select count(*) as count from reports where forum=? and reporter=? and created>?", forum["id"], reporter, now - 3600)
    if filed and filed["count"] >= development("reports/limit", REPORT_LIMIT):
        return (429, "errors.report_limit_exceeded")
    report = mochi.uid()
    mochi.db.execute("insert into reports (id, forum, reporter, type, target, author, reason, details, created) values (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        report, forum["id"], reporter, kind, target, item["member"], reason, details, now)
    # The moderators' notification, the reporter left out so a moderator
    # reporting another's content is not told of their own report.
    notify_moderators(forum["id"], "report/" + kind, {"reporter": name, "reason": reason}, reporter, source_id=report)
    return None

# report_file(forum, user, kind, target, reason, details) files the user's
# report: on a forum we own here, else with its owner, who answers any
# refusal. Answers (result, None) or (None, failure).
def report_file(forum, user, kind, target, reason, details):
    if owned(forum["id"]):
        failure = report_take(forum, user, kind, target, reason, details, member_name(forum["id"], user))
    else:
        response = mochi.remote.request(forum["id"], "forums", "report/submit", {"type": kind, "target": target, "reason": reason, "details": details})
        failure = remote_failure(response, 400) if response.get("error") else None
    if failure:
        return None, failure
    return {"success": True}, None

# community_report(forum, kind, item, reason, details) reports a post or
# comment (kind) of a community on another network to its moderators there,
# who hold its reports: through the linked account's report call for one read
# through a Lemmy account, as a Flag from the hosted account to the group for
# one joined. The reason goes as the reporter reads it, with the details.
# Answers (result, None) or (None, failure).
def community_report(forum, kind, item, reason, details):
    text = details if reason == "other" else reason_label(reason) + (": " + details if details else "")
    if is_joined(forum):
        acc = joined_account(forum)
        if not acc or not acc.get("enabled", 1):
            return None, (403, "errors.account_not_linked")
        if not remote_ok(item.get("remote")):
            return None, (404, "errors." + kind + "_not_found")
        result = mochi.account.activity(acc["id"], {"type": "Flag", "object": item["remote"], "content": text, "summary": text, "audience": forum["address"], "to": [forum["address"]]})
        if not result or not result.get("id"):
            return None, (502, "errors.community_unavailable")
        return {"success": True}, None
    acc = community_account(forum)
    if not acc or not acc.get("enabled", 1):
        return None, (403, "errors.account_not_linked")
    remote = community_remote(item, kind)
    if not remote:
        return None, (404, "errors." + kind + "_not_found")
    if lemmy_send(acc, kind + "/report", {kind + "_id": int(remote[len(kind) + 1:]), "reason": text}) == None:
        return None, (502, "errors.community_unavailable")
    return {"success": True}, None

# member_name(forum_id, id) -> how a person is named to a forum's moderators:
# their name on its roster, else in the directory, else as someone unknown.
def member_name(forum_id, id):
    member = mochi.db.row("select name from members where forum=? and id=?", forum_id, id)
    if member and member["name"]:
        return member["name"]
    entry = mochi.directory.get(id)
    if entry and entry.get("name"):
        return entry["name"]
    return mochi.app.label("notifications.mention.author_unknown")

# Report a post
# post_report reports a post, for a reason from the fixed list and details
# required where the reason is "other". The owner holds the reports and
# applies every other rule. Answers (result, None) or (None, failure).
def post_report(forum_input, post_id, user, reason, details):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        return None, (404, "errors.post_not_found")

    if post["member"] == user:
        return None, (400, "errors.cannot_report_your_own_content")

    if reason not in REPORT_REASONS:
        return None, (400, "errors.invalid_reason")

    details = cap_text(details)
    if reason == "other" and not details:
        return None, (400, "errors.details_required_for_other_reason")

    if is_community(forum):
        return community_report(forum, "post", post, reason, details)
    return report_file(forum, user, "post", post_id, reason, details)

def action_post_report(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_report(a.input("forum"), a.input("post"), a.user.identity.id, a.input("reason"), a.input("details", ""))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Report a comment
# comment_report is post_report for a comment.
def comment_report(forum_input, comment_id, user, reason, details):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment:
        return None, (404, "errors.comment_not_found")

    if comment["member"] == user:
        return None, (400, "errors.cannot_report_your_own_content")

    if reason not in REPORT_REASONS:
        return None, (400, "errors.invalid_reason")

    details = cap_text(details)
    if reason == "other" and not details:
        return None, (400, "errors.details_required_for_other_reason")

    if is_community(forum):
        return community_report(forum, "comment", comment, reason, details)
    return report_file(forum, user, "comment", comment_id, reason, details)

def action_comment_report(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = comment_report(a.input("forum"), a.input("comment"), a.user.identity.id, a.input("reason"), a.input("details", ""))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# List reports for a forum (moderator view)
# The owner-side moderation reports payload for a forum this host owns. `status`
# is already validated to pending/resolved/all. Names are resolved in one query,
# falling back to the entity directory only for ids no member row covers, and
# each report is enriched with a preview of the content it targets. Shared by
# the HTTP owner path and the delegated-moderator P2P path.
def moderation_reports_data(forum, status):
    if status == "all":
        reports = mochi.db.rows(
            "select * from reports where forum=? order by created desc limit 100",
            forum["id"])
    else:
        reports = mochi.db.rows(
            "select * from reports where forum=? and status=? order by created desc limit 100",
            forum["id"], status)

    name_ids = []
    for r in reports:
        name_ids.append(r["reporter"])
        name_ids.append(r["author"])
        if r.get("resolver"):
            name_ids.append(r["resolver"])
    names = people_names(forum["id"], name_ids)

    # A name, or nothing for the client to show as unknown: never the id.
    for r in reports:
        r["reporter_name"] = names.get(r["reporter"], "")
        r["author_name"] = names.get(r["author"], "")
        if r.get("resolver"):
            r["resolver_name"] = names.get(r["resolver"], "")
        if r["type"] == "post":
            post = mochi.db.row("select title, body from posts where id=?", r["target"])
            if post:
                r["content_title"] = post["title"]
                r["content_preview"] = text_cut_plain(post["body"], 200)
                r["attachments"] = attachment_list(r["target"], forum["id"])
        elif r["type"] == "comment":
            comment = mochi.db.row("select body from comments where id=?", r["target"])
            if comment:
                r["content_preview"] = text_cut_plain(comment["body"], 200)

    return {"forum": strip_forum_config(forum, False), "reports": reports}


# moderation_reports lists a forum's reports with status pending, resolved or
# all for a moderator, from its owner where the forum is not ours.
def moderation_reports(forum_input, user, status):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    # If we don't own the forum, proxy request to owner via P2P event
    if not owned(forum["id"]):
        response = mochi.remote.request(forum["id"], "forums", "moderation/reports", {"status": status})
        if response and response.get("error"):
            return None, remote_failure(response, 403)
        return strip_remote_urls(remote_clean(response, forum["id"])), None

    if status not in ["pending", "resolved", "all"]:
        return None, (400, "errors.invalid_status")

    return moderation_reports_data(forum, status), None

def action_moderation_reports(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = moderation_reports(a.input("forum"), a.user.identity.id, a.input("status", "pending"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# report_settle settles a pending report on a forum we own: remove the
# reported content if the moderator chose to, mark the report resolved, update
# the other moderators' queues, and tell the reporter what became of it.
# Shared by the owner's own action and both moderator paths.
def report_settle(forum, report, resolver, action):
    now = mochi.time.now()
    # The removal's reason is the report's, a code each reader is shown in
    # their own language, held as any moderation reason is.
    reason = reason_clean(report["reason"])
    if action == "removed":
        if report["type"] == "post":
            post = mochi.db.row("select * from posts where id=? and forum=?", report["target"], forum["id"])
            if post and post.get("status") != "removed":
                post_status_set(forum["id"], post, "removed", resolver, reason, resolver)
                log_moderation(forum["id"], resolver, "remove", "post", report["target"], report["author"], reason)
                notify_moderation_action(forum["id"], report["author"], "remove", "post", reason, target_id=report["target"])
                broadcast_event(forum["id"], "post/remove", {
                    "id": report["target"], "remover": resolver, "reason": reason
                })
        elif report["type"] == "comment":
            comment = mochi.db.row("select * from comments where id=? and forum=?", report["target"], forum["id"])
            if comment and comment.get("status") != "removed":
                comment_status_set(forum["id"], comment, "removed", resolver, reason, resolver)
                log_moderation(forum["id"], resolver, "remove", "comment", report["target"], report["author"], reason)
                notify_moderation_action(forum["id"], report["author"], "remove", "comment", reason, target_id=report["target"])
                broadcast_event(forum["id"], "comment/remove", {
                    "id": report["target"], "post": comment["post"], "remover": resolver, "reason": reason
                })

    mochi.db.execute(
        "update reports set status='resolved', resolver=?, action=?, resolved=? where id=?",
        resolver, action, now, report["id"])

    log_moderation(forum["id"], resolver, "resolve_report", "report", report["id"], report["author"], action)

    broadcast_event(forum["id"], "report/resolve", {
        "id": report["id"],
        "action": action,
        "resolver": resolver
    })

    # The outcome travels in the reason field; the reporter's side renders it.
    # A moderator settling their own report needs no telling.
    if report["reporter"] != resolver:
        notify_moderation_action(forum["id"], report["reporter"], "report", report["type"], action, target_id=report["id"])

# Resolve a report
# report_resolve settles a pending report as a moderator, action "removed" or
# "ignored"; the owner settles it where the forum is not ours.
def report_resolve(forum_input, report_id, user, action):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    # If we don't own the forum, proxy request to owner via P2P event
    if not owned(forum["id"]):
        response = mochi.remote.request(forum["id"], "forums", "moderation/report/resolve", {"report": report_id, "action": action})
        if response and response.get("error"):
            return None, remote_failure(response, 400)
        return {"success": True}, None

    report = mochi.db.row("select * from reports where id=? and forum=?", report_id, forum["id"])
    if not report:
        return None, (404, "errors.report_not_found")

    if report.get("status") != "pending":
        return None, (400, "errors.report_already_resolved")

    if action not in ["removed", "ignored"]:
        return None, (400, "errors.invalid_action")

    report_settle(forum, report, user, action)
    return {"success": True}, None

def action_report_resolve(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = report_resolve(a.input("forum"), a.input("report"), a.user.identity.id, a.input("action"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# MODERATION QUEUE ACTION

# Get the moderation queue (pending posts, comments, and reports)
# The owner-side moderation queue payload: pending posts, comments and grouped
# reports for a forum this host owns. Both the HTTP owner path
# (action_moderation_queue) and the delegated-moderator P2P path
# (event_moderation_queue) return exactly this, so the queries and the counts
# cannot drift between them.
def moderation_queue_data(forum):
    posts = mochi.db.rows(
        "select id, forum, title, body, member, name, created from posts where forum=? and status='pending' order by created asc",
        forum["id"])
    for p in posts:
        p["attachments"] = attachment_list(p["id"], forum["id"])

    comments = mochi.db.rows(
        "select id, body, post, member, name, created, attachment from comments where forum=? and status='pending' order by created asc",
        forum["id"])
    for c in comments:
        c["attachments"] = attachment_list(c["id"], forum["id"], kind="comment")
        c["attachment_name"] = comment_anchor_name(c)
    reports = mochi.db.rows("""
        select type, target, author, reason, min(id) as id, min(details) as details,
               min(reporter) as reporter, min(created) as created, count(*) as count
        from reports
        where forum=? and status='pending'
        group by type, target
        order by count desc, created asc
    """, forum["id"])
    return moderation_queue_counted(forum, posts, comments, reports)

# moderation_queue_counted(forum, posts, comments, reports) -> the queue
# payload with its counts.
def moderation_queue_counted(forum, posts, comments, reports):
    return {
        "forum": strip_forum_config(forum, False),
        "posts": posts,
        "comments": comments,
        "reports": reports,
        "counts": {
            "posts": len(posts),
            "comments": len(comments),
            "reports": len(reports),
            "total": len(posts) + len(comments) + len(reports)
        }
    }


def action_moderation_queue(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    if not check_access_remote(a, forum["id"], "moderate"):
        a.error.label(403, "errors.not_allowed_to_moderate")
        return

    # If we don't own the forum, proxy request to owner via P2P event, part by
    # part. A queue that stopped short is refused rather than shown short.
    if not owned(forum["id"]):
        response, lists, complete = part_gather(forum["id"], "moderation/queue", {}, None, QUEUE_SPECS, QUEUE_ORDER, development("views/time", VIEW_TIME))
        if response.get("error"):
            remote_error(a, response, 403)
            return
        if lists == None:
            return {"data": strip_remote_urls(remote_clean(response, forum["id"]))}
        if not complete:
            a.error.label(502, "errors.remote")
            return
        # The rows are the owner's word: only dicts are kept, and they sort on
        # numbers alone, so a row of another shape cannot raise.
        posts = sorted([p for p in lists["posts"] if type(p) == "dict"], key=lambda p: number(p.get("created")))
        comments = sorted([c for c in lists["comments"] if type(c) == "dict"], key=lambda c: number(c.get("created")))
        reports = sorted(sorted([r for r in lists["reports"] if type(r) == "dict"], key=lambda r: number(r.get("created"))), key=lambda r: number(r.get("count")), reverse=True)
        answer = response.get("forum")
        return {"data": strip_remote_urls(remote_clean(moderation_queue_counted(answer if type(answer) == "dict" else {}, posts, comments, reports), forum["id"]))}

    return {"data": moderation_queue_data(forum)}

# MODERATION SETTINGS ACTIONS

# Get moderation settings for a forum (owner only)
def action_moderation_settings(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # Only owner can view/modify settings
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_allowed")
        return

    return {
        "data": {
            "settings": {
                "moderation_posts": forum.get("moderation_posts", 0),
                "moderation_comments": forum.get("moderation_comments", 0),
                "moderation_new": forum.get("moderation_new", 0),
                "new_user_days": forum.get("new_user_days", 0),
                "post_limit": forum.get("post_limit", 0),
                "comment_limit": forum.get("comment_limit", 0),
                "limit_window": forum.get("limit_window", 3600)
            }
        }
    }

# Save moderation settings for a forum (owner only)
def action_moderation_settings_save(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    # Only owner can modify settings
    if not owned(forum["id"]):
        a.error.label(403, "errors.not_allowed")
        return

    # Get and validate settings
    moderation_posts = a.input("moderation_posts")
    moderation_comments = a.input("moderation_comments")
    moderation_new = a.input("moderation_new")
    new_user_days = a.input("new_user_days")
    post_limit = a.input("post_limit")
    comment_limit = a.input("comment_limit")
    limit_window = a.input("limit_window")

    updates = []
    params = []

    if moderation_posts != None:
        updates.append("moderation_posts=?")
        params.append(1 if moderation_posts in ["1", "true", True] else 0)

    if moderation_comments != None:
        updates.append("moderation_comments=?")
        params.append(1 if moderation_comments in ["1", "true", True] else 0)

    if moderation_new != None:
        updates.append("moderation_new=?")
        params.append(1 if moderation_new in ["1", "true", True] else 0)

    if new_user_days != None:
        if not mochi.text.valid(new_user_days, "natural"):
            a.error.label(400, "errors.invalid_new_user_days")
            return
        updates.append("new_user_days=?")
        params.append(int(new_user_days))

    if post_limit != None:
        if not mochi.text.valid(post_limit, "natural"):
            a.error.label(400, "errors.invalid_post_limit")
            return
        updates.append("post_limit=?")
        params.append(int(post_limit))

    if comment_limit != None:
        if not mochi.text.valid(comment_limit, "natural"):
            a.error.label(400, "errors.invalid_comment_limit")
            return
        updates.append("comment_limit=?")
        params.append(int(comment_limit))

    if limit_window != None:
        if not mochi.text.valid(limit_window, "natural"):
            a.error.label(400, "errors.invalid_limit_window")
            return
        val = int(limit_window)
        if val < 60:
            a.error.label(400, "errors.limit_window_too_short")
            return
        updates.append("limit_window=?")
        params.append(val)

    if updates:
        params.append(forum["id"])
        mochi.db.execute("update forums set " + ", ".join(updates) + " where id=?", *params)

    return {"data": {"success": True}}

# View moderation log
# The owner-side moderation log payload for a forum this host owns. `limit` is
# already parsed and clamped by the caller. Names are resolved in one query; for
# a restriction the subject is the target, and author_name is the field the
# moderation UI reads for both kinds of entry. Shared by the HTTP owner path and
# the delegated-moderator P2P path. A page is the newest `limit` entries older
# than `before` (log_cursor), with `more` saying whether older ones follow and
# `next` the cursor that asks for them, so the whole log can be read a page at
# a time.
def moderation_log_data(forum, limit, before=None):
    page, args = "", []
    if before:
        page, args = " and (created<? or (created=? and id<?))", [before["created"], before["created"], before["id"]]
    logs = mochi.db.rows(
        "select * from moderation where forum=?" + page + " order by created desc, id desc limit ?",
        forum["id"], *(args + [limit + 1])) or []
    more = len(logs) > limit
    logs = logs[:limit]

    name_ids = []
    for entry in logs:
        name_ids.append(entry["moderator"])
        if entry["author"]:
            name_ids.append(entry["author"])
        elif entry["type"] == "user":
            name_ids.append(entry["target"])
    names = people_names(forum["id"], name_ids)
    for entry in logs:
        if entry["moderator"] in names:
            entry["moderator_name"] = names[entry["moderator"]]
        if entry["author"]:
            if entry["author"] in names:
                entry["author_name"] = names[entry["author"]]
        elif entry["type"] == "user":
            if entry["target"] in names:
                entry["author_name"] = names[entry["target"]]

    answer = {"entries": logs, "more": more}
    if more and logs:
        answer["next"] = str(logs[-1]["created"]) + ":" + logs[-1]["id"]
    return answer

# log_cursor(value) -> where a page of the moderation log starts: the
# {created, id} of the last entry the page before showed, from its "next"
# ("created:id"); None for the first page, False for a value of another shape.
def log_cursor(value):
    if value == None or value == "":
        return None
    created, _, id = str(value).partition(":")
    if not mochi.text.valid(created, "integer") or created.startswith("-") or not mochi.text.valid(id, "id"):
        return False
    return {"created": int(created), "id": id}


# moderation_log lists a forum's moderation log for a moderator, from its
# owner where the forum is not ours. limit is the count asked for as a string,
# or None for 50; at most 200. before is the cursor of the page before
# ("created:id", the previous page's next), or None for the newest page.
def moderation_log(forum_input, user, limit, before=None):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_remote_user(user, forum["id"], "moderate"):
        return None, (403, "errors.not_allowed_to_moderate")

    cursor = log_cursor(before)
    if cursor == False:
        return None, (400, "errors.invalid_data")

    # If we don't own the forum, proxy request to owner via P2P event
    if not owned(forum["id"]):
        request = {"limit": limit or "50"}
        if cursor:
            request["before"] = before
        response = mochi.remote.request(forum["id"], "forums", "moderation/log", request)
        if response and response.get("error"):
            return None, remote_failure(response, 403)
        return remote_clean(response, forum["id"]), None

    count = 50
    if limit and mochi.text.valid(limit, "natural"):
        count = min(int(limit), 200)

    return moderation_log_data(forum, count, cursor), None

def action_moderation_log(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = moderation_log(a.input("forum"), a.user.identity.id, a.input("limit"), a.input("before"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Vote on a post
# post_vote casts the user's vote on a post: "up", "down", or "" or "none" to
# clear it. Answers (result, None) or (None, failure).
def post_vote(forum_input, post_id, user_id, vote):
    # "none" in URL path means remove vote
    if vote == "none":
        vote = ""
    if vote not in ["up", "down", ""]:
        return None, (400, "errors.invalid_vote")

    # Try to find the post locally, bound to the ROUTED forum: without the
    # binding a vote addressed to forum A acts on a post in forum B. Not an
    # escalation - the gate below keys on the row's own forum either way - but
    # it is the binding every other entity-scoped handler here applies, and a
    # miss simply falls through to the remote branch below, which is what "not
    # held locally" already meant.
    routed = get_forum(forum_input) if forum_input else None
    post = None
    if routed:
        post = mochi.db.row("select * from posts where id=? and forum=?", post_id, routed["id"])

    if post:
        forum = get_forum(post["forum"])
        if not forum:
            return None, (404, "errors.forum_not_found")

        if is_community(forum):
            return community_vote(forum, post, None, user_id, vote)

        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner checks access locally
            if not check_access_user(user_id, forum["id"], "vote"):
                return None, (403, "errors.not_allowed_to_vote")
            # A banned user keeps their view/vote grant, so enforce the
            # restriction layer too (muted users may still vote).
            restriction = check_restriction(forum["id"], user_id, "vote")
            if restriction:
                return None, (403, "errors.restriction_" + restriction)
            # We own the forum: upsert or delete the vote row, then derive
            # posts.up/down from the votes log.
            prior = group_vote_remote("post", post["id"], user_id)
            if vote == "":
                mochi.db.execute("delete from votes where post=? and comment='' and voter=?", post["id"], user_id)
            else:
                mochi.db.execute("insert into votes ( forum, post, comment, voter, vote ) values ( ?, ?, '', ?, ? ) on conflict ( forum, post, comment, voter ) do update set vote=excluded.vote",
                    forum["id"], post["id"], user_id, vote)
            recount_post_votes(post["id"])
            group_publish_vote(forum, user_id, "post", post["id"], post.get("remote", ""), vote, prior)

            now = mochi.time.now()
            mochi.db.execute("update posts set updated=? where id=?", now, post["id"])
            mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
            mochi.db.commit.fire("posts", "update", post["id"])

            # Broadcast the new counts to members, and nothing of who voted:
            # not even as the member to skip, which rides in the payload.
            updated_post = mochi.db.row("select up, down from posts where id=?", post["id"])
            broadcast_event(forum["id"], "post/update",
                {"id": post["id"], "up": updated_post["up"], "down": updated_post["down"]})
            # Explicit WS with voter as sender so the post author's tab doesn't
            # filter the on_db_commit-emitted post/edit (sender=author).
            broadcast_websocket(forum["id"], {"type": "post/update", "forum": forum["id"], "post": post["id"], "sender": user_id})

            # Update user interests from vote
            if vote:
                update_interests_from_vote(post["id"], vote == "up")
        else:
            # We're a subscriber - check access with owner first
            access_response = mochi.remote.request(forum["id"], "forums", "access/check", {
                "operations": ["vote"],
                "user": user_id,
            })
            if not access_response.get("vote", False):
                return None, (403, "errors.not_allowed_to_vote")

            # Send vote to forum owner
            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "post/vote"},
                {"post": post["id"], "vote": vote if vote else "none"}
            )

            # Record the user's own vote for the arrow highlight only. Never
            # touch posts.up / posts.down here - the owner's counts arrive via
            # the post/update broadcast.
            prior = group_vote_remote("post", post["id"], user_id)
            if vote == "":
                mochi.db.execute("delete from votes where post=? and comment='' and voter=?", post["id"], user_id)
            else:
                mochi.db.execute("insert into votes ( forum, post, comment, voter, vote ) values ( ?, ?, '', ?, ? ) on conflict ( forum, post, comment, voter ) do update set vote=excluded.vote",
                    forum["id"], post["id"], user_id, vote)
            group_publish_vote(forum, user_id, "post", post["id"], post.get("remote", ""), vote, prior)

        return {"forum": forum["id"], "post": post["id"]}, None

    # Post not found locally - send vote to remote forum
    if not forum_input or not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.post_not_found")

    # Check access with remote forum owner
    access_response = mochi.remote.request(forum_input, "forums", "access/check", {
        "operations": ["vote"],
        "user": user_id,
    })
    if not access_response.get("vote", False):
        return None, (403, "errors.not_allowed_to_vote")

    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "post/vote"},
        {"post": post_id, "vote": vote if vote else "none"}
    )

    return {"forum": forum_input, "post": post_id}, None

def action_post_vote(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = post_vote(a.input("forum"), a.input("post"), a.user.identity.id, a.input("vote"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# Vote on a comment
# comment_vote is post_vote for a comment.
def comment_vote(forum_input, comment_id, user_id, vote):
    # "none" in URL path means remove vote
    if vote == "none":
        vote = ""
    if vote not in ["up", "down", ""]:
        return None, (400, "errors.invalid_vote")

    # Bound to the ROUTED forum, exactly as post_vote is.
    routed = get_forum(forum_input) if forum_input else None
    comment = None
    if routed:
        comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, routed["id"])

    if comment:
        forum = get_forum(comment["forum"])
        if not forum:
            return None, (404, "errors.forum_not_found")

        if is_community(forum):
            post = mochi.db.row("select * from posts where id=? and forum=?", comment["post"], forum["id"])
            if not post:
                return None, (404, "errors.post_not_found")
            return community_vote(forum, post, comment, user_id, vote)

        # Check if we own this forum
        is_owner = owned(forum["id"])

        if is_owner:
            # Owner checks access locally
            if not check_access_user(user_id, forum["id"], "vote"):
                return None, (403, "errors.not_allowed_to_vote")
            # A banned user keeps their view/vote grant, so enforce the
            # restriction layer too (muted users may still vote).
            restriction = check_restriction(forum["id"], user_id, "vote")
            if restriction:
                return None, (403, "errors.restriction_" + restriction)
            # We own the forum - process locally and broadcast to members.
            # Same derive-from-log shape as post votes; see
            # post_vote owner branch for the replication rationale.
            prior = group_vote_remote("comment", comment["id"], user_id)
            if vote == "":
                mochi.db.execute("delete from votes where comment=? and voter=?", comment["id"], user_id)
            else:
                mochi.db.execute("insert into votes ( forum, post, comment, voter, vote ) values ( ?, ?, ?, ?, ? ) on conflict ( forum, post, comment, voter ) do update set vote=excluded.vote",
                    forum["id"], comment["post"], comment["id"], user_id, vote)
            recount_comment_votes(comment["id"])
            group_publish_vote(forum, user_id, "comment", comment["id"], comment.get("remote", ""), vote, prior)

            now = mochi.time.now()
            mochi.db.execute("update posts set updated=? where id=?", now, comment["post"])
            mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
            mochi.db.commit.fire("comments", "update", comment["id"])

            # Broadcast the new counts to members, and nothing of who voted
            updated_comment = mochi.db.row("select up, down from comments where id=?", comment["id"])
            broadcast_event(forum["id"], "comment/update",
                {"id": comment["id"], "post": comment["post"], "up": updated_comment["up"], "down": updated_comment["down"]})
            broadcast_websocket(forum["id"], {"type": "comment/update", "forum": forum["id"], "post": comment["post"], "comment": comment["id"], "sender": user_id})
        else:
            # We're a subscriber - check access with owner first
            access_response = mochi.remote.request(forum["id"], "forums", "access/check", {
                "operations": ["vote"],
                "user": user_id,
            })
            if not access_response.get("vote", False):
                return None, (403, "errors.not_allowed_to_vote")

            # Send vote to forum owner
            mochi.message.send(
                {"from": user_id, "to": forum["id"], "service": "forums", "event": "comment/vote"},
                {"comment": comment["id"], "vote": vote if vote else "none"}
            )

            # Record the user's own vote for the arrow highlight only;
            # comments.up / comments.down arrive from the owner via the
            # comment/update broadcast.
            prior = group_vote_remote("comment", comment["id"], user_id)
            if vote == "":
                mochi.db.execute("delete from votes where comment=? and voter=?", comment["id"], user_id)
            else:
                mochi.db.execute("insert into votes ( forum, post, comment, voter, vote ) values ( ?, ?, ?, ?, ? ) on conflict ( forum, post, comment, voter ) do update set vote=excluded.vote",
                    forum["id"], comment["post"], comment["id"], user_id, vote)
            group_publish_vote(forum, user_id, "comment", comment["id"], comment.get("remote", ""), vote, prior)
        return {"forum": forum["id"], "post": comment["post"]}, None

    # Comment not found locally - send vote to remote forum
    if not forum_input or not mochi.text.valid(forum_input, "entity"):
        return None, (404, "errors.comment_not_found")

    # Check access with remote forum owner
    access_response = mochi.remote.request(forum_input, "forums", "access/check", {
        "operations": ["vote"],
        "user": user_id,
    })
    if not access_response.get("vote", False):
        return None, (403, "errors.not_allowed_to_vote")

    mochi.message.send(
        {"from": user_id, "to": forum_input, "service": "forums", "event": "comment/vote"},
        {"comment": comment_id, "vote": vote if vote else "none"}
    )

    return {"forum": forum_input, "comment": comment_id}, None

def action_comment_vote(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = comment_vote(a.input("forum"), a.input("comment"), a.user.identity.id, a.input("vote"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}


# ACCESS MANAGEMENT

# Get access rules for a forum
def action_access(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return

    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    if not check_access(a, forum["id"], "manage"):
        a.error.label(403, "errors.not_allowed")
        return

    # Get owner - if we own this entity, use current user's info
    owner = None
    if owned(forum["id"]):
        if a.user and a.user.identity:
            owner = {"id": a.user.identity.id, "name": a.user.identity.name}

    resource = "forum/" + forum["id"]
    rules = mochi.access.list.resource(resource)

    # Group rules by subject to handle deny rules correctly
    subjects = {}
    for rule in rules:
        subject = rule.get("subject", "")
        grant = rule.get("grant", 1)
        operation = rule.get("operation", "")

        if subject not in subjects:
            subjects[subject] = {"grant": grant, "operation": operation}
        elif grant == 0:
            # Deny rule takes precedence
            subjects[subject] = {"grant": 0, "operation": "none"}
        elif subjects[subject]["grant"] == 1:
            # Keep the allow rule (they're equivalent since we store one level)
            pass

    # Build access list with resolved names
    access_list = []
    for subject, info in subjects.items():
        # Resolve names for subjects
        name = ""
        if subject and subject not in ("*", "+") and not subject.startswith("#"):
            if subject.startswith("@"):
                # Look up group name
                group_id = subject[1:]  # Remove @ prefix
                group = mochi.group.get(group_id)
                if group:
                    name = group.get("name", group_id)
            elif mochi.text.valid(subject, "entity"):
                # Try directory first (for user identities), then local entities
                entry = mochi.directory.get(subject)
                if entry:
                    name = entry.get("name", "")
                else:
                    entity = mochi.entity.info(subject)
                    if entity:
                        name = entity.get("name", "")

        is_owner = owner and subject == owner.get("id")
        level = "none" if info["grant"] == 0 else info["operation"]
        access_list.append({
            "id": subject,
            "name": name,
            "level": level,
            "owner": is_owner
        })

    return {
        "data": {
            "forum": forum,
            "access": access_list,
            "levels": ACCESS_LEVELS
        }
    }

# Set access level for a user
def action_access_set(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = access_set(a.input("forum"), a.user.identity.id, a.input("target"), a.input("level"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# access_exclude(subject, resource, granter) gives a group "No access": its
# rules replaced by a single "*" deny, which core takes as a veto over every
# group's grant on the resource. A deny of each level, what a group's none
# was, lost to another of the member's groups allowing one.
def access_exclude(subject, resource, granter):
    # In one write where core offers it, so a failure part way cannot leave
    # the group with some of its rules or none.
    if hasattr(mochi.access, "replace"):
        mochi.access.replace(subject, resource, {"*": False}, granter)
        return
    for op in ACCESS_LEVELS + ["manage", "*"]:
        mochi.access.revoke(subject, resource, op)
    mochi.access.deny(subject, resource, "*", granter)

# access_veto(resource) gives each group holding no allow on resource the
# single "*" deny a group's "No access" is (access_exclude), for the none
# stored before as a deny of each level.
def access_veto(resource):
    groups = {}
    for rule in mochi.access.list.resource(resource) or []:
        subject = rule.get("subject", "")
        if subject.startswith("@"):
            groups.setdefault(subject, []).append(rule)
    for subject, rules in groups.items():
        if any([rule.get("grant") for rule in rules]):
            continue
        if len(rules) == 1 and rules[0].get("operation") == "*":
            continue
        access_exclude(subject, resource, rules[0].get("granter", ""))

# access_set gives a person, group or the special subjects a level of access
# to a forum as its manager: revoking what they had, denying every level for
# none (a group's none the single "*" deny of access_exclude), and telling a
# person granted something new on their own server.
def access_set(forum_input, user_id, target, level):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_user(user_id, forum["id"], "manage"):
        return None, (403, "errors.not_allowed")

    # Allow special subjects (*, +), groups (@name), and valid entity IDs
    if target not in ["*", "+"] and not str(target or "").startswith("@") and not mochi.text.valid(target, "entity"):
        return None, (400, "errors.invalid_target")

    if level not in ACCESS_LEVELS + ["none"]:
        return None, (400, "errors.invalid_access_level")

    resource = "forum/" + forum["id"]
    granter = user_id
    # Whether the grant gives a person something they could not already do,
    # read before the old rules go: only that is worth telling them.
    person = mochi.text.valid(target, "entity") and target != forum_owner(forum["id"])
    news = person and level != "none" and not check_event_access(target, forum["id"], level)

    if level == "none" and str(target).startswith("@"):
        access_exclude(target, resource, granter)
    else:
        # Revoke all existing access levels first
        for op in ACCESS_LEVELS + ["manage", "*"]:
            mochi.access.revoke(target, resource, op)

        # Set the new level
        if level == "none":
            # Store deny rules for all levels to block access
            for op in ACCESS_LEVELS:
                mochi.access.deny(target, resource, op, granter)
        else:
            # Grant the new level
            mochi.access.allow(target, resource, level, granter)

    # The rules bind this server's checks; a member reads their own host's
    # copy and stays on the fan-out, which only a removal reaches. The owner
    # passes every check and is never dropped.
    roster_reconcile(forum["id"], True)

    group_refresh(forum["id"])

    # Tell them, on their own server, so an invitee to a private forum can
    # find it: it is not in the directory. Where they are a member of another
    # forum of this user's, it is told through that forum too, which their
    # server holds, so it is told however many notices strangers have raised
    # there (event_access_relayed); the two are one notice there.
    if news:
        grant = {"level": level, "name": forum["name"], "grant": mochi.uid()}
        mochi.message.send(
            {"from": forum["id"], "to": target, "service": "forums", "event": "access/granted"},
            grant
        )
        relay = access_relay(forum["id"], target)
        if relay:
            mochi.message.send(
                {"from": relay, "to": target, "service": "forums", "event": "access/relayed"},
                dict(grant, forum=forum["id"])
            )

    return {"forum": forum["id"], "target": target, "level": level}, None

# access_relay(forum_id, person) -> another forum of this user's own that the
# person is a member of, for a grant in the forum to be told through
# (event_access_relayed), or None where they are a member of none.
def access_relay(forum_id, person):
    for row in mochi.db.rows("select forum from members where id=? and forum!=? limit 100", person, forum_id) or []:
        if owned(row["forum"]):
            return row["forum"]
    return None

# Revoke all access for a user
def action_access_revoke(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = access_revoke(a.input("forum"), a.user.identity.id, a.input("target"))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

# access_revoke takes back every rule a subject has on a forum, as its
# manager, so they fall back to what everyone has.
def access_revoke(forum_input, user_id, target):
    forum = get_forum(forum_input)
    if not forum:
        return None, (404, "errors.forum_not_found")

    if not check_access_user(user_id, forum["id"], "manage"):
        return None, (403, "errors.not_allowed")

    # Allow special subjects (*, +), groups (@name), and valid entity IDs
    if target not in ["*", "+"] and not str(target or "").startswith("@") and not mochi.text.valid(target, "entity"):
        return None, (400, "errors.invalid_target")

    resource = "forum/" + forum["id"]

    # Revoke all access levels
    for op in ACCESS_LEVELS + ["manage", "*"]:
        mochi.access.revoke(target, resource, op)

    # Those left unable to view the forum leave its roster, as for a block.
    roster_reconcile(forum["id"], True)

    return {"forum": forum["id"], "target": target}, None



# holder(object, kind, forum_id) -> the status, hidden mark and member of the
# post (kind "object") or comment (kind "comment") of forum_id that an
# attachment row's owner names, else None. A comment's row is never judged
# against the posts table, nor a post's against the comments.
def holder(object, kind, forum_id):
    table = {"object": "posts", "comment": "comments"}.get(kind)
    if not table:
        return None
    return mochi.db.row("select status, hidden, member from " + table + " where id=? and forum=?", object, forum_id)

# holder_seen(target, viewer) -> whether viewer, who does not moderate the
# forum, may see the files of the item holder answered target for: an approved
# one, or their own while it is pending, which one their shadowban hid stays to
# them (status_seen). Both attachment gates ask it, so neither tells an author
# what the other hides.
def holder_seen(target, viewer):
    return target["status"] == "approved" or (status_seen(target) == "pending" and target["member"] == viewer)

# Attachment routes are public so anonymous viewers can load a public forum's
# files. attachment_serve does no access check, so serve_attachment is the gate:
# view access on a.user, and the attachment bound to a post or comment in this
# forum.
def action_attachment(a):
    serve_attachment(a, "")

def action_attachment_thumbnail(a):
    serve_attachment(a, "thumbnail")

def action_attachment_preview(a):
    serve_attachment(a, "preview")

def action_attachment_medium(a):
    serve_attachment(a, "medium")

def serve_attachment(a, variant):
    attachment = a.input("id")
    forum_id = a.input("forum")
    forum = get_forum(forum_id)
    if not forum:
        # A forum we don't hold: the viewer browsed it through its owner (the
        # remote branch of action_view), so its attachments come from the owner
        # the same way, and the owner's event_attachment_fetch decides the
        # viewer's access. Browsing addresses a forum by entity id.
        if not mochi.text.valid(forum_id, "entity"):
            a.error.label(404, "errors.attachment_not_found")
            return
        attachment_relay(a, forum_id, attachment, variant=variant)
        return
    user_id = a.user.identity.id if a.user and a.user.identity else None

    # The gate and the binding both run for forums we own AND for replicas.
    # Never defer to "the owning server enforces access when the library
    # pulls over P2P": that holds only until the bytes are cached locally,
    # after which core serves them from disk and the owner is never consulted
    # again - so a revoked or deleted source keeps serving. Do not gate on
    # mochi.entity.info() either: it returns None for a remote entity, which
    # read as "public" and made the check a no-op on every replica.
    # check_access derives its subject from a.user, so an anonymous caller is
    # tested against the "*" grant alone - a public forum we own carries it, a
    # private one does not.
    if not can_view_forum(a, forum_id, user_id):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return

    # attachment_serve does no access check: the view gate ran above and
    # `visible` binds the attachment to this forum and hides a removed or
    # someone else's pending object.
    def visible(obj, kind):
        target = holder(obj, kind, forum_id)
        if not target:
            return False
        if check_access(a, forum_id, "moderate"):
            return True
        return holder_seen(target, user_id)

    # On a forum another server owns, a file this copy holds no row for (a
    # pending item's, which is never sent to members) or would refuse the
    # caller (a removed or someone else's pending item, which a moderator may
    # see though this copy carries none of the forum's rules) is relayed from
    # the owner, whose event_attachment_fetch applies the view, moderate and
    # pending rules to the caller. The relay asks as a signed-in caller.
    if user_id and mochi.text.valid(forum_id, "entity") and not owned(forum_id):
        row = attachment_row(attachment) if attachment_identifier(attachment) else None
        if not row or not attachment_bound(row, forum_id, visible):
            attachment_relay(a, forum_id, attachment, variant=variant)
            return

    # Only the owner adopts legacy remote-provenance rows on first serve (the
    # adopt pull opens as the forum entity, which sender_check refuses for
    # anyone else); replicas pull to cache.
    attachment_serve(a, attachment, forum_id, variant=variant, member=visible,
        adopt=bool(mochi.entity.get(forum_id)))

# EVENTS

# Handle attachment view request (stream-based request/response)
def event_attachment_fetch(e):
    # The library runs the responder sequence (requester from the signed header,
    # authorize, bind, serve); the callbacks decide view access and that the
    # target post/comment is visible to the requester. `to` is routing only -
    # for a member-held upload it is the user's identity - so the forum comes
    # from the requested row.
    id = e.content("id")
    forum_id = ""
    if attachment_identifier(id):
        row = attachment_row(id)
        if row:
            table = "comments" if row["kind"] == "comment" else "posts"
            obj = mochi.db.row("select forum from " + table + " where id=?", row["object"])
            if obj:
                forum_id = obj["forum"]
    requester = e.header("from")

    def authorize(sender, container):
        # The forum's own entity may always fetch bytes bound to it - that is
        # the owner taking a member's upload in (attachment_accept / adopt).
        if sender == container:
            return True
        # Access is grants plus membership, never the entity's privacy field -
        # that decides directory publication only. A public forum carries the
        # wildcard view grant creation writes, so it passes this same check.
        return check_event_access(sender, container, "view")

    def visible(obj, kind):
        target = holder(obj, kind, forum_id)
        if not target:
            return False
        # The forum's own entity sees everything bound to it: the pending
        # status this predicate guards is moderation state, and the moderating
        # host is exactly the one pulling a pending submission's bytes in.
        if requester == forum_id:
            return True
        if check_event_access(requester, forum_id, "moderate"):
            return True
        # The author is the signed sender, never a claim in the request.
        return holder_seen(target, requester)

    attachment_respond(e, forum_id, authorize, member=visible)

# Received a comment from forum owner
def event_mention_notify(e):
    """Member receives a mention notification from a forum owner."""
    forum_id = e.header("from")
    # Only for a forum this user holds. Core authenticates "from" to an entity
    # the sender owns, so this drops mentions forged from a stranger's own
    # forum.
    if not get_forum(forum_id):
        return
    post_id = e.content("post") or ""
    if not mochi.text.valid(post_id, "id"):
        post_id = ""
    # Key on the mentioning comment when there is one: keyed on the post, a
    # mention in a comment reads as a repeat of the post's own and is neither
    # counted nor delivered. An owner too old to send it keys on the post.
    comment = e.content("comment") or ""
    if not mochi.text.valid(comment, "id"):
        comment = ""
    # The post's title and the author's name as this replica holds them, where
    # it holds the rows already; else the event's, each held to what such a
    # field may be, so no peer puts text of any length or a value of another
    # type into the user's notifications. The excerpt is cut as the owner cuts
    # it.
    post = mochi.db.row("select title, name from posts where id=? and forum=?", post_id, forum_id) if post_id else None
    written = mochi.db.row("select name from comments where id=? and forum=?", comment, forum_id) if comment else None
    title = post["title"] if post else e.content("title")
    if not mochi.text.valid(title, "name"):
        title = ""
    # This handler runs on the recipient's host, so mochi.app.label resolves in
    # the recipient's own language.
    author = written["name"] if written else (post["name"] if post and not comment else e.content("author"))
    if not mochi.text.valid(author, "name"):
        author = mochi.app.label("notifications.mention.author_unknown")
    excerpt = e.content("excerpt")
    excerpt = text_cut_plain(excerpt, 80) if type(excerpt) == "string" else ""
    # Build the link locally from the forum fingerprint rather than trusting a
    # sender-supplied url, so a forged mention cannot carry an arbitrary target.
    fp = forum_fingerprint(forum_id)
    url = "/forums/" + fp if fp else "/forums"
    event_id = "mention:" + (comment or post_id or forum_id)
    body = mochi.app.label("notifications.body.mentioned_you", author=author, excerpt=excerpt)
    notify("mention", forum_id, title, body, url, event_id=event_id)

# unsubscribe_stale asks the owner to drop us when a broadcast arrives for a
# forum we no longer hold. action_subscribe writes the local row before
# notifying the owner, so a missing row is always a stale roster entry, never an
# in-flight subscribe. Headers invert: from=forum, to=this member.
def unsubscribe_stale(e):
    forum_id = e.header("from")
    member_id = e.header("to")
    if forum_id and member_id:
        mochi.message.send({"from": member_id, "to": forum_id, "service": "forums", "event": "unsubscribe"})

def event_comment_create_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    id = e.content("id")
    if not mochi.text.valid(id, "id"):
        return

    up = count_content(e, "up")
    down = count_content(e, "down")

    # If comment exists, update vote counts and mark as approved (subscription sync
    # / approval). Scope to the sending forum so another forum can't tamper with
    # this forum's comment rows in your replica (cross-forum tampering).
    if mochi.db.exists("select id from comments where id=? and forum=?", id, forum["id"]):
        hold_cancel(forum["id"])
        mochi.db.execute("update comments set up=?, down=?, status='approved' where id=? and forum=?", up, down, id, forum["id"])
        if remote_ok(e.content("remote")) and not remote_held(forum["id"], str(e.content("remote")), id):
            mochi.db.execute("update comments set remote=? where id=? and forum=? and remote=''", str(e.content("remote")), id, forum["id"])
        return

    # An id a post has, or another forum's comment, is not this forum's to
    # write: what is hung on the id would hang on that row too.
    if identifier_foreign(id, "comments", forum["id"]):
        return

    post = e.content("post")
    if not mochi.db.exists("select id from posts where forum=? and id=?", forum["id"], post):
        # Out-of-order delivery: post hasn't arrived yet. Resync from
        # owner so we converge on the next event.
        request_resync(forum["id"])
        return

    parent = e.content("parent") or ""
    member = e.content("member")
    name = name_strip(e.content("name"))
    body = e.content("body")
    created = e.content("created")

    # A parent is a comment id or nothing; the threads a client draws hang on it.
    if parent and (type(parent) != "string" or not mochi.text.valid(parent, "id")):
        return
    # An author is a Mochi identity or a person's own identifier on another
    # network; a release before this one dropped the latter.
    if not mochi.text.valid(member, "author"):
        return
    if not mochi.text.valid(name, "name"):
        return
    if not mochi.text.valid(body, "text"):
        return

    # Validate timestamp is within reasonable range (not more than 1 day in future
    # or 1 year in past). A non-numeric peer value would raise the comparison, so
    # reject the event as malformed first.
    now = mochi.time.now()
    if type(created) not in ("int", "float") or created > now + 86400 or created < now - 31536000:
        return

    # The anchor is the owner's judgement, but bind against the attachment
    # rows we hold rather than trusting the id blind; one we cannot resolve
    # stores as unanchored (the caption path makes the same trade).
    anchor = comment_anchor(post, forum["id"], e.content("attachment"))

    # insert or ignore (not replace): don't overwrite a colliding id from another
    # forum. An owner from before subscribers pulled their history pushes it,
    # with when a comment was edited.
    # The people its writer picked as mentioned, kept with the copy.
    mentions = mention_ids(e.content("mentions"))
    mochi.db.execute("insert or ignore into comments ( id, forum, post, parent, member, name, body, up, down, created, edited, attachment, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
        id, forum["id"], post, parent, member, name, body, up, down, created, count_content(e, "edited"), anchor, mention_stored(mentions))
    # One row answers for each record: a record another row of the forum
    # holds is left off this one rather than refused by the unique index.
    if remote_ok(e.content("remote")) and not remote_held(forum["id"], str(e.content("remote")), id):
        mochi.db.execute("update comments set remote=? where id=? and forum=?", str(e.content("remote")), id, forum["id"])

    # Store attachment metadata from the event, on this forum's row only.
    attachments_land(e.content("attachments"), "comments", id, forum["id"])

    mochi.db.execute("update posts set updated=? where id=?", created, post)
    recount_post_comments(post)
    mochi.db.execute("update forums set updated=? where id=?", created, forum["id"])

    # Notify connected subscribers' tabs so the new comment appears without reload.
    mochi.db.commit.fire("comments", "insert", id)

    # Catch-up "sync" comments are history, as in event_post_create_event.
    if not e.content("sync") and mochi.db.exists("select id from comments where id=? and forum=?", id, forum["id"]):
        row = mochi.db.row("select id, member, name, title, body, mentions from posts where id=? and forum=?", post, forum["id"])
        notify_activity(forum, e.header("to"), row, {"id": id, "parent": parent, "member": member, "name": name, "body": body, "mentions": mentions})

# Received a comment submission from member (we are forum owner)
def event_comment_submit_event(e):
    # Every refusal below tells the sender: the submitter holds the comment as
    # pending for optimistic display, and without a reject it sits pending
    # forever.
    sender_id = e.header("from")
    comment_id = e.content("id")

    forum = get_forum(e.header("to"))
    if not forum:
        # From the entity addressed, which this user owns as the event reached
        # them: a reject from no entity is refused by core, and the sender's
        # pending copy, held against that entity, is what it clears.
        send_reject(e.header("to"), sender_id, "comment", comment_id, "forum_not_found")
        return

    refusal = write_refusal(forum, sender_id, "comment")
    if refusal:
        send_reject(forum["id"], sender_id, "comment", comment_id, refusal)
        return

    # Check rate limit (skip for moderators)
    moderator = check_event_access(sender_id, forum["id"], "moderate")
    if not moderator:
        if check_rate_limit(forum, sender_id, "comment"):
            send_reject(forum["id"], sender_id, "comment", comment_id, "rate_limited")
            return

    # Get sender name from members table, fall back to directory lookup
    member = mochi.db.row("select name from members where forum=? and id=?", forum["id"], sender_id)
    sender_name = member["name"] if member and member["name"] else ""
    if not sender_name:
        entity = mochi.directory.get(sender_id)
        sender_name = entity["name"] if entity and entity["name"] else mochi.app.label("notifications.mention.author_unknown")

    id = comment_id
    if not mochi.text.valid(id, "id"):
        send_reject(forum["id"], sender_id, "comment", id, "invalid")
        return

    # The member's record on the community and their address there (phase
    # 20), a claim until the group's inbox shows it, as for a post.
    remote = e.content("remote")
    address = e.content("address")
    existing = mochi.db.row("select member, status, hidden, remote from comments where id=? and forum=?", id, forum["id"])
    if existing and remote_ok(address) and existing["member"] == address:
        # Their record reached the group's inbox before this event and was
        # kept by their address: the comment is theirs where that record is
        # the address's Create naming this comment.
        if existing["remote"] and group_member_of(forum["id"], address) in ("", sender_id) and group_published(forum, "comment", id, sender_id, address, existing["remote"]):
            mochi.db.execute("update comments set member=?, name=? where id=?", sender_id, sender_name, id)
            group_address_record(forum["id"], sender_id, address)
            send_status(forum["id"], sender_id, "comment", id, status_seen(existing))
            return
    if existing and existing["member"] == sender_id:
        # A re-delivered submit of the author's own comment, as for a post: a
        # reject would make their copy delete itself while this side still
        # holds the comment, and the status is what their pending row waits
        # for.
        send_status(forum["id"], sender_id, "comment", id, status_seen(existing))
        return
    # Any other holder of the id, a post or a comment in any forum, refuses it:
    # posts and comments share one id space, and the sender does not choose
    # a row to hang its comment on.
    if identifier_held(id):
        send_reject(forum["id"], sender_id, "comment", id, "duplicate")
        return

    post_id = e.content("post")
    post = mochi.db.row("select * from posts where forum=? and id=?", forum["id"], post_id)
    if not post:
        send_reject(forum["id"], sender_id, "comment", id, "post_not_found")
        return

    # Check if post is locked
    if post.get("locked"):
        send_reject(forum["id"], sender_id, "comment", id, "locked")
        return

    parent = e.content("parent") or ""
    if parent and not mochi.db.exists("select id from comments where forum=? and post=? and id=?", forum["id"], post_id, parent):
        send_reject(forum["id"], sender_id, "comment", id, "invalid")
        return

    body = e.content("body")
    if not mochi.text.valid(body, "text"):
        send_reject(forum["id"], sender_id, "comment", id, "invalid")
        return

    now = mochi.time.now()

    status = status_initial(forum, sender_id, "comment", moderator)

    # The submitter's anchor is a claim; the owner bounds it to the post's
    # own attachments, exactly as it bounds a caption edit. An id the post
    # does not hold is dropped, never stored.
    anchor = comment_anchor(post_id, forum["id"], e.content("attachment"))

    # The people the submitter picked as mentioned, kept with the row so a
    # held comment is told of them on approval.
    mentions = mention_ids(e.content("mentions"))

    remote, claim = group_claim(forum, "comment", id, sender_id, address, remote)
    mochi.db.execute("replace into comments ( id, forum, post, parent, member, name, body, status, hidden, created, attachment, remote, claim, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
        id, forum["id"], post_id, parent, sender_id, sender_name, body, status, status_hidden(status), now, anchor, remote, claim, mention_stored(mention_kept(forum["id"], body, mentions)))
    if status == "approved":
        mochi.db.commit.fire("comments", "insert", id)

    # Resolve the sender's optimistic pending row. Withheld for a shadowbanned
    # sender, as in event_post_submit_event.
    if status != "removed":
        send_status(forum["id"], sender_id, "comment", id, status)

    # Store the submission's attachment metadata and take the bytes in from
    # the sender now, while it is online; a pull that fails heals on serve.
    attachments = e.content("attachments") or []
    if attachments:
        attachment_accept(attachments, sender_id, id, forum["id"], kind="comment")

    mochi.db.execute("update posts set updated=? where id=?", now, post_id)
    recount_post_comments(post_id)
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])

    # Only broadcast if approved, from the rows the owner stored: what the
    # submitter sent beyond them, an attachment refused or a key added, goes
    # no further.
    if status == "approved":
        broadcast_event(forum["id"], "comment/create", comment_wire(mochi.db.row("select * from comments where id=?", id)))
        group_announce_item(forum, "comment", id)
        if body:
            notify_mentions(forum["id"], post_id, body, sender_id, sender_name, id, mentions)
        notify_activity(forum, forum_owner(forum["id"]), post, {"id": id, "parent": parent, "member": sender_id, "name": sender_name, "body": body, "mentions": mentions})
    elif status == "pending":
        notify_moderators(forum["id"], "pending/comment", {"author": sender_name, "post": post.get("title") or ""}, sender_id, source_id=id)

# Received a comment edit request from member (we are forum owner)
def event_comment_edit_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender_id = e.header("from")
    comment_id = e.content("id")
    if not mochi.text.valid(comment_id, "id"):
        return

    comment = mochi.db.row("select * from comments where forum=? and id=?", forum["id"], comment_id)
    if not comment:
        return

    # Check authorization: must be comment author
    if sender_id != comment["member"]:
        send_comment_correction(forum["id"], sender_id, comment_id)
        return

    # As for posts: the HTTP owner path refuses a removed comment, and this is
    # the only gate the subscriber path passes through.
    if comment.get("status") == "removed":
        send_comment_correction(forum["id"], sender_id, comment_id)
        return

    # An edit publishes as a new comment does, under the same access and
    # restrictions; a refusal puts the author's copy back.
    if write_refusal(forum, sender_id, "comment"):
        send_comment_correction(forum["id"], sender_id, comment_id)
        return

    body = e.content("body")
    if not mochi.text.valid(body, "text"):
        send_comment_correction(forum["id"], sender_id, comment_id)
        return

    now = mochi.time.now()

    # The edit's uploads and order, as a post's edit takes them.
    attachments_apply(e, sender_id, comment_id, forum["id"], "comment")

    # Update the comment. The people picked in the edited text replace the
    # stored list; an edit from a client that sends none keeps those of it
    # the new text still names (mention_update).
    mentions = mention_ids(e.content("mentions"))
    mochi.db.execute("update comments set body=?, edited=? where id=?", body, now, comment_id)
    kept = mention_update("comment", comment_id, forum["id"], body, mentions)
    mochi.db.execute("update posts set updated=? where id=?", now, comment["post"])
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])

    # Broadcast update to all members, with the attachments as they now are
    comment_data = {
        "id": comment_id,
        "post": comment["post"],
        "body": body,
        "edited": now,
        "attachments": attachments_wire(comment_id, kind="comment"),
    }
    if kept != None:
        comment_data["mentions"] = kept
    broadcast_event(forum["id"], "comment/edit", comment_data)
    mochi.db.commit.fire("comments", "update", comment_id)
    mentions_edited(forum, comment, comment["post"], comment_id, sender_id, body, mentions)

# Received a comment delete request from member (we are forum owner)
def event_comment_delete_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender_id = e.header("from")
    comment_id = e.content("id")
    if not mochi.text.valid(comment_id, "id"):
        return

    comment = mochi.db.row("select * from comments where forum=? and id=?", forum["id"], comment_id)
    if not comment:
        return

    # Check authorization: must be comment author
    if sender_id != comment["member"]:
        send_comment_correction(forum["id"], sender_id, comment_id)
        return

    # The comment and every reply under it, the list the members are sent:
    # each deletes exactly the ids named.
    comment_ids = comment_purge(forum["id"], comment, sender_id)
    broadcast_event(forum["id"], "comment/delete", {"ids": comment_ids, "post": comment["post"]})

# Received a comment update from forum owner
def event_comment_update_event(e):
    id = e.content("id")
    forum_id = e.header("from")
    old_comment = mochi.db.row("select * from comments where forum=? and id=?", forum_id, id)
    if not old_comment:
        return

    now = mochi.time.now()
    up = count_content(e, "up")
    down = count_content(e, "down")
    mochi.db.execute("update comments set up=?, down=? where id=?", up, down, id)
    mochi.db.execute("update posts set updated=? where id=?", now, old_comment["post"])
    mochi.db.execute("update forums set updated=? where id=?", now, old_comment["forum"])
    mochi.db.commit.fire("comments", "update", id)
    # Re-emit with no sender so the comment author's tab isn't filtered by
    # on_db_commit's sender=comment.member. The owner does not say who voted:
    # nothing here needs it to redraw a count.
    broadcast_websocket(old_comment["forum"], {"type": "comment/update", "forum": old_comment["forum"], "post": old_comment["post"], "comment": id, "sender": ""})

# Received a comment edit from forum owner
def event_comment_edit_event(e):
    id = e.content("id")
    forum_id = e.header("from")
    old_comment = mochi.db.row("select * from comments where forum=? and id=?", forum_id, id)
    if not old_comment:
        # The edit arrived for a comment we don't hold (an ordering race, or a
        # correction re-push after we optimistically deleted it). Pull the dump
        # to converge, exactly as event_post_edit_event does.
        request_resync(forum_id)
        return

    body = e.content("body")
    edited = e.content("edited")

    if not mochi.text.valid(body, "text"):
        return

    now = mochi.time.now()
    mochi.db.execute("update comments set body=?, edited=? where id=?", body, edited_clean(edited), id)
    mentions = mention_ids(e.content("mentions"))
    if mentions != None:
        mochi.db.execute("update comments set mentions=? where id=?", mention_stored(mentions), id)
    mochi.db.execute("update posts set updated=? where id=?", now, old_comment["post"])
    mochi.db.execute("update forums set updated=? where id=?", now, old_comment["forum"])

    # The comment's attachments as the owner now holds them, as a post's edit
    # carries them.
    attachments_replace(e, id, "comment")

    mochi.db.commit.fire("comments", "update", id)

# Received a comment delete from forum owner
def event_comment_delete_event(e):
    forum_id = e.header("from")
    forum = get_forum(forum_id)
    if not forum:
        return

    # The owner names every comment it deleted, replies included; only
    # comments of this forum's post go.
    comments_purge(forum_id, e.content("post"), e.content("ids"))

# Received a comment vote from member (we are forum owner)
def event_comment_vote_event(e):
    comment_id = e.content("comment")
    if not comment_id:
        return

    # Bound to the forum the vote was sent to: found by id alone, a vote
    # addressed to one forum landed on another's comment.
    forum = get_forum(e.header("to"))
    if not forum:
        return
    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment:
        return

    sender_id = e.header("from")
    if not check_event_access(sender_id, forum["id"], "vote"):
        return
    # A banned sender keeps their vote grant; drop their vote (muted may vote).
    if check_restriction(forum["id"], sender_id, "vote"):
        return

    vote = e.content("vote")
    # Handle "none" as vote removal
    if vote == "none":
        vote = ""
    if vote not in ["up", "down", ""]:
        return

    # Upsert / delete the voter's row, then derive the new counts from
    # the votes log. The recount UPDATE replicates with its SELECT
    # subqueries intact, so paired owner replicas re-derive against
    # their own votes table on apply and converge.
    if vote == "":
        mochi.db.execute("delete from votes where comment=? and voter=?", comment_id, sender_id)
    else:
        mochi.db.execute("insert or replace into votes ( forum, post, comment, voter, vote ) values ( ?, ?, ?, ?, ? )",
            forum["id"], comment["post"], comment_id, sender_id, vote)
    recount_comment_votes(comment_id)

    now = mochi.time.now()
    mochi.db.execute("update posts set updated=? where id=?", now, comment["post"])
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
    mochi.db.commit.fire("comments", "update", comment_id)

    # Broadcast the new counts to all members, the voter too, whose copy takes
    # them from here: skipping the voter would name them in the payload.
    updated_comment = mochi.db.row("select up, down from comments where id=?", comment_id)
    broadcast_event(forum["id"], "comment/update",
        {"id": comment_id, "post": comment["post"], "up": updated_comment["up"], "down": updated_comment["down"]})
    broadcast_websocket(forum["id"], {"type": "comment/update", "forum": forum["id"], "post": comment["post"], "comment": comment_id, "sender": sender_id})

# Received a member access update from forum owner
def event_post_create_event(e):
    forum_id = e.header("from")
    forum = get_forum(forum_id)
    if not forum:
        return

    id = e.content("id")
    if not mochi.text.valid(id, "id"):
        return

    up = count_content(e, "up")
    down = count_content(e, "down")
    comments_count = count_content(e, "comments")

    # If post exists, update vote counts and status (for subscription sync and approval).
    # Scope to the sending forum so a forum you also subscribe to cannot overwrite
    # another forum's post counts/status in your replica (cross-forum tampering).
    if mochi.db.exists("select id from posts where id=? and forum=?", id, forum["id"]):
        hold_cancel(forum["id"])
        mochi.db.execute("update posts set up=?, down=?, comments=?, status='approved' where id=? and forum=?", up, down, comments_count, id, forum["id"])
        if remote_ok(e.content("remote")) and not remote_held(forum["id"], str(e.content("remote")), id):
            mochi.db.execute("update posts set remote=? where id=? and forum=? and remote=''", str(e.content("remote")), id, forum["id"])
        # The tags it was given while held, which the approval carries.
        tags_land(forum["id"], id, e.content("tags"))
        return

    # An id a comment has, or another forum's post, is not this forum's to
    # write: what is hung on the id would hang on that row too.
    if identifier_foreign(id, "posts", forum["id"]):
        return

    member = e.content("member")
    name = name_strip(e.content("name"))
    title = e.content("title")
    body = e.content("body")
    created = e.content("created")

    # An author is a Mochi identity or a person's own identifier on another
    # network; a release before this one dropped the latter.
    if not mochi.text.valid(member, "author"):
        return
    if not mochi.text.valid(name, "name"):
        return
    if not mochi.text.valid(title, "name"):
        return
    if not mochi.text.valid(body, "text"):
        return

    # Validate timestamp is within reasonable range (not more than 1 day in future
    # or 1 year in past). A non-numeric peer value would raise the comparison, so
    # reject the event as malformed first.
    now = mochi.time.now()
    if type(created) not in ("int", "float") or created > now + 86400 or created < now - 31536000:
        return

    card = link_content(e)
    sensitive, language = marks_content(e)
    # insert or ignore (not replace): a genuinely new post inserts, but a colliding
    # id that belongs to a different forum must not be overwritten/moved into this one.
    # An owner from before subscribers pulled their history pushes it to a new
    # subscriber, with when a post was edited.
    # The people its writer picked as mentioned, kept with the copy.
    mentions = mention_ids(e.content("mentions"))
    mochi.db.execute("insert or ignore into posts ( id, forum, member, name, title, body, up, down, comments, created, updated, edited, url, thumbnail, embed, sensitive, language, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
        id, forum["id"], member, name, title, body, up, down, comments_count, created, created, count_content(e, "edited"), card[0], card[1], card[2], sensitive, language, mention_stored(mentions))
    # One row answers for each record (event_comment_create_event).
    if remote_ok(e.content("remote")) and not remote_held(forum["id"], str(e.content("remote")), id):
        mochi.db.execute("update posts set remote=? where id=? and forum=?", str(e.content("remote")), id, forum["id"])

    # Store attachment metadata from the event, on this forum's row only.
    attachments_land(e.content("attachments"), "posts", id, forum["id"])

    # And its tags, which come with it rather than an event each.
    tags_land(forum["id"], id, e.content("tags"))

    mochi.db.execute("update forums set updated=? where id=?", created, forum["id"])

    mochi.db.commit.fire("posts", "insert", id)

    # An owner from before subscribers pulled their history marks the posts it
    # pushes a new subscriber "sync"; they are history, not news. A colliding
    # id another forum holds was ignored above, so only a row this forum now
    # holds counts.
    if not e.content("sync") and mochi.db.exists("select id from posts where id=? and forum=?", id, forum["id"]):
        notify_activity(forum, e.header("to"), {"id": id, "member": member, "name": name, "title": title, "body": body, "mentions": mentions})

# Received a rejection from forum owner — our submitted post was refused.
# Remove the optimistic pending row and signal the web tab to show a toast.
def event_post_reject_event(e):
    post_id = e.content("id")
    if not mochi.text.valid(post_id, "id"):
        return

    # Only the forum the post was submitted to may reject it. Scope to the
    # sending forum so a peer can't drop a pending post in another of the user's
    # forums by guessing its (client-generated) id.
    forum_id = e.header("from")
    row = mochi.db.row("select id from posts where id=? and forum=? and status='pending'", post_id, forum_id)
    if not row:
        return

    reason = e.content("reason") or "server_error"
    detail = e.content("detail") or ""

    mochi.db.execute("delete from posts where id=? and forum=? and status='pending'", post_id, forum_id)
    mochi.db.execute("delete from follows where forum=? and post=?", forum_id, post_id)

    broadcast_websocket(forum_id, {
        "type": "post/reject",
        "forum": forum_id,
        "post": post_id,
        "reason": reason,
        "detail": detail,
    })

# Received a comment rejection from the forum owner (we are the submitter).
# Mirrors event_post_reject_event: clear the optimistic pending row and tell
# the open tab why, so a declined comment stops looking like it is still on
# its way.
def event_comment_reject_event(e):
    comment_id = e.content("id")
    if not mochi.text.valid(comment_id, "id"):
        return

    # Only the forum the comment was submitted to may reject it. Scope to the
    # sending forum so a peer cannot drop a pending comment in another of the
    # user's forums by guessing its (client-generated) id.
    forum_id = e.header("from")
    row = mochi.db.row("select post from comments where id=? and forum=? and status='pending'", comment_id, forum_id)
    if not row:
        return

    reason = e.content("reason") or "server_error"
    detail = e.content("detail") or ""

    mochi.db.execute("delete from comments where id=? and forum=? and status='pending'", comment_id, forum_id)

    broadcast_websocket(forum_id, {
        "type": "comment/reject",
        "forum": forum_id,
        "post": row["post"],
        "comment": comment_id,
        "reason": reason,
        "detail": detail,
    })

# The forum tells us what became of a post we submitted to it. Scoped to the
# sending forum AND to a post we authored, so a forum can only ever correct the
# status of our own submission in its own forum - every other member's rows
# arrive through the normal fan-out and are not reachable from here.
def event_post_status_event(e):
    post_id = e.content("id")
    if not mochi.text.valid(post_id, "id"):
        return

    status = e.content("status")
    if status not in ("approved", "pending", "removed"):
        return

    forum_id = e.header("from")
    author_id = e.header("to")
    row = mochi.db.row("select id, status from posts where id=? and forum=? and member=?", post_id, forum_id, author_id)
    if not row:
        return

    hold_cancel(forum_id)
    post_status_set(forum_id, row, status)

# The forum tells us what became of a comment we submitted to it. Mirrors
# event_post_status_event, including the author scope.
def event_comment_status_event(e):
    comment_id = e.content("id")
    if not mochi.text.valid(comment_id, "id"):
        return

    status = e.content("status")
    if status not in ("approved", "pending", "removed"):
        return

    forum_id = e.header("from")
    author_id = e.header("to")
    row = mochi.db.row("select id, post, status from comments where id=? and forum=? and member=?", comment_id, forum_id, author_id)
    if not row:
        return

    hold_cancel(forum_id)
    comment_status_set(forum_id, row, status)

# Received a post submission from member (we are forum owner)
def event_post_submit_event(e):
    sender_id = e.header("from")
    post_id = e.content("id")

    forum = get_forum(e.header("to"))
    if not forum:
        # No local forum row: the sender's reference is stale, or the entity
        # addressed is no forum. Rejected from that entity, as for a comment.
        send_reject(e.header("to"), sender_id, "post", post_id, "forum_not_found")
        return

    # Send only the stable reason code; the requesting side localises it in
    # its own language (it has no access to ours).
    refusal = write_refusal(forum, sender_id, "post")
    if refusal:
        send_reject(forum["id"], sender_id, "post", post_id, refusal)
        return

    # Check rate limit (skip for moderators)
    moderator = check_event_access(sender_id, forum["id"], "moderate")
    if not moderator:
        if check_rate_limit(forum, sender_id, "post"):
            send_reject(forum["id"], sender_id, "post", post_id, "rate_limited")
            return

    # Get sender name from members table, fall back to directory lookup
    member = mochi.db.row("select name from members where forum=? and id=?", forum["id"], sender_id)
    sender_name = member["name"] if member and member["name"] else ""
    if not sender_name:
        entity = mochi.directory.get(sender_id)
        sender_name = entity["name"] if entity and entity["name"] else mochi.app.label("notifications.mention.author_unknown")

    if not mochi.text.valid(post_id, "id"):
        send_reject(forum["id"], sender_id, "post", post_id, "invalid")
        return
    id = post_id

    # The member's record on the community and their address there, where
    # their server published the post as their own account (phase 20): a
    # claim until the group's inbox shows it (group_claim).
    remote = e.content("remote")
    address = e.content("address")
    existing = mochi.db.row("select member, status, hidden, remote from posts where id=? and forum=?", id, forum["id"])
    if existing and remote_ok(address) and existing["member"] == address:
        # Their record reached the group's inbox before this event and was
        # kept by their address. The post is theirs where that record is the
        # address's Create naming this post; another member naming a
        # stranger's post by its author's address is refused below as a
        # duplicate.
        if existing["remote"] and group_member_of(forum["id"], address) in ("", sender_id) and group_published(forum, "post", id, sender_id, address, existing["remote"]):
            mochi.db.execute("update posts set member=?, name=? where id=?", sender_id, sender_name, id)
            group_address_record(forum["id"], sender_id, address)
            send_status(forum["id"], sender_id, "post", id, status_seen(existing))
            return
    if existing and existing["member"] == sender_id:
        # A re-delivered submit of the author's own post. A reject would make
        # the author's copy delete itself while this side still holds the post;
        # the status message is what their pending row is waiting for.
        send_status(forum["id"], sender_id, "post", id, status_seen(existing))
        return
    # Any other holder of the id, a post or a comment in any forum, refuses it:
    # posts and comments share one id space, and the sender does not choose a
    # row to hang its post on.
    if identifier_held(id):
        send_reject(forum["id"], sender_id, "post", id, "duplicate")
        return

    title = e.content("title")
    if not mochi.text.valid(title, "name"):
        send_reject(forum["id"], sender_id, "post", id, "invalid")
        return

    body = e.content("body")
    if not mochi.text.valid(body, "text"):
        send_reject(forum["id"], sender_id, "post", id, "invalid")
        return

    status = status_initial(forum, sender_id, "post", moderator)

    # Resolve the sender's optimistic pending row. Not for a shadowbanned
    # sender: that status is deliberately invisible to them, and their copy
    # showing 'pending' is the point.
    if status != "removed":
        send_status(forum["id"], sender_id, "post", id, status)

    # Store the submission's attachment metadata and take the bytes in from
    # the sender now, while it is online; a pull that fails heals on serve.
    attachments = e.content("attachments") or []
    if attachments:
        attachment_accept(attachments, sender_id, id, forum["id"])

    remote, claim = group_claim(forum, "post", id, sender_id, address, remote)
    sensitive, language = marks_content(e)
    post_land(forum, sender_id, sender_name, id, title, body, status, e.content("tags"), card=link_content(e), remote=remote, sensitive=sensitive, language=language, claim=claim, mentions=mention_ids(e.content("mentions")))

# Land a post on the forum we own: write the row at `status`, apply the
# submitter's tags, and fan out or queue for moderation. Shared by a member's
# submit event, the owner's own help-app post, which lands here directly
# rather than round-tripping a submit to itself, and a post from another
# network. `tags` are validated here: a list of at most TAGS_SUBMIT labels,
# anything else none; only the help app supplies them ("introduction" /
# "question") so the forum's filter-by-tag UI can group help-app submissions.
# The fan-out is built from the stored rows, its attachments and tags with it.
# `exclude` is a member id the post/create broadcast skips: the owner posting
# their own copy. `remote` is the post's record on the fediverse, which no
# other row of the forum may hold, and `claim` the account a member's submit
# says published it, until the group's inbox shows it did (group_claim).
# `mentions` is the ids the writer picked as mentioned (mention_ids), kept
# with the row so a held post is told of them on approval; None where the
# writer's client sent none.
def post_land(forum, member, name, id, title, body, status, tags, exclude=None, card=("", "", ""), remote="", sensitive=0, language="", claim="", mentions=None):
    now = mochi.time.now()
    # One row per record in the forum (remote_held): a record another row
    # holds is not this post's.
    if remote and remote_held(forum["id"], remote, id):
        remote, claim = "", ""
    mochi.db.execute("replace into posts ( id, forum, member, name, title, body, status, hidden, created, updated, url, thumbnail, embed, remote, claim, sensitive, language, mentions ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
        id, forum["id"], member, name, title, body, status, status_hidden(status), now, now, card[0], card[1], card[2], remote, claim, sensitive, language, mention_stored(mention_kept(forum["id"], body, mentions)))
    if status == "approved":
        mochi.db.commit.fire("posts", "insert", id)

    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])

    if type(tags) not in ("list", "tuple"):
        tags = []
    for raw in tags[:TAGS_SUBMIT]:
        label = validate_tag(raw)
        if not label:
            continue
        if mochi.db.exists("select id from tags where object=? and label=?", id, label):
            continue
        tag_id = mochi.uid()
        mochi.db.execute("insert into tags (id, object, label) values (?, ?, ?)", tag_id, id, label)
        mochi.db.commit.fire("tags", "insert", tag_id)

    # Only broadcast if approved
    if status == "approved":
        broadcast_event(forum["id"], "post/create", post_wire(mochi.db.row("select * from posts where id=?", id)), exclude)
        if body:
            notify_mentions(forum["id"], id, body, member, name, "", mentions)
        notify_activity(forum, forum_owner(forum["id"]), {"id": id, "member": member, "name": name, "title": title, "body": body, "mentions": mentions})
        group_announce_item(forum, "post", id)

        # Schedule AI tagging
        if forum.get("ai_mode", ""):
            mochi.schedule.after("schedule_ai_tag", {"forum": forum["id"], "post": id}, 0)
    elif status == "pending":
        notify_moderators(forum["id"], "pending/post", {"author": name}, member, source_id=id)

# Received a post edit request from member (we are forum owner)
def event_post_edit_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender_id = e.header("from")
    post_id = e.content("id")
    if not mochi.text.valid(post_id, "id"):
        return

    post = mochi.db.row("select * from posts where forum=? and id=?", forum["id"], post_id)
    if not post:
        return

    # Check authorization: must be post author
    if sender_id != post["member"]:
        send_post_correction(forum["id"], sender_id, post_id)
        return

    # A removed post is not editable. The HTTP owner path refuses it
    # (errors.this_post_has_been_removed); without the same check here an author
    # can rewrite what a moderator removed, and the rewrite is re-broadcast.
    if post.get("status") == "removed":
        send_post_correction(forum["id"], sender_id, post_id)
        return

    # An edit publishes as a new post does, under the same access and
    # restrictions; a refusal puts the author's copy back.
    if write_refusal(forum, sender_id, "post"):
        send_post_correction(forum["id"], sender_id, post_id)
        return

    title = e.content("title")
    if not mochi.text.valid(title, "name"):
        send_post_correction(forum["id"], sender_id, post_id)
        return

    body = e.content("body")
    if not mochi.text.valid(body, "text"):
        send_post_correction(forum["id"], sender_id, post_id)
        return

    now = mochi.time.now()

    # The edit's uploads, their bytes taken in from the sender while it is
    # online (a pull that fails heals on serve), and its order, as a comment's
    # edit takes them. A missing order is "no change" - only an
    # explicitly-supplied list, empty or not, decides what survives.
    if attachments_apply(e, sender_id, post_id, forum["id"], "object"):
        comment_anchors_prune(post_id, forum["id"])

    # Apply the author's caption edits, bounded to this post's rows exactly as
    # the order is: the author may annotate the post's own attachments and
    # nothing else. Values are reduced like any peer text.
    caption_edits = e.content("captions")
    if type(caption_edits) == "dict":
        for att in attachment_list(post_id, forum["id"]):
            if att["id"] in caption_edits:
                caption = attachment_text(caption_edits[att["id"]], attachment_text_maximum)
                if caption != att.get("caption", ""):
                    attachment_update(att["id"], caption, att.get("description", ""))  # attachment-ok: the post's own rows, for a sender the handler checked

    # Update the post. The people picked in the edited text replace the
    # stored list; an edit from a client that sends none keeps those of it
    # the new text still names (mention_update).
    sensitive, language = marks_content(e, post)
    mentions = mention_ids(e.content("mentions"))
    mochi.db.execute("update posts set title=?, body=?, sensitive=?, language=?, updated=?, edited=? where id=?", title, body, sensitive, language, now, now, post_id)
    kept = mention_update("post", post_id, forum["id"], body, mentions)
    card = None
    if e.content("url") != None:
        card = link_content(e)
        mochi.db.execute("update posts set url=?, thumbnail=?, embed=? where id=?", card[0], card[1], card[2], post_id)
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])

    # Broadcast update to all members with attachment metadata
    post_data = link_fields({
        "id": post_id,
        "title": title,
        "body": body,
        "edited": now,
        "sensitive": sensitive,
        "language": language,
    }, card)
    if kept != None:
        post_data["mentions"] = kept
    post_data["attachments"] = attachment_list(post_id, forum["id"])
    broadcast_event(forum["id"], "post/edit", post_data)
    mochi.db.commit.fire("posts", "update", post_id)
    mentions_edited(forum, post, post_id, "", sender_id, body, mentions)

    # Re-tag with AI if enabled
    if forum.get("ai_mode", ""):
        mochi.db.execute("delete from tags where object=? and source='ai'", post_id)
        ai_entities_cancel(post_id)
        mochi.schedule.after("schedule_ai_tag", {"forum": forum["id"], "post": post_id}, 0)

# Received a post delete request from member (we are forum owner)
def event_post_delete_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender_id = e.header("from")
    post_id = e.content("id")
    if not mochi.text.valid(post_id, "id"):
        return

    post = mochi.db.row("select * from posts where forum=? and id=?", forum["id"], post_id)
    if not post:
        return

    # Check authorization: must be post author
    if sender_id != post["member"]:
        send_post_correction(forum["id"], sender_id, post_id)
        return

    post_purge(forum["id"], post_id, sender_id)
    broadcast_event(forum["id"], "post/delete", {"id": post_id})

# Received a post update from forum owner
def event_post_update_event(e):
    id = e.content("id")
    if not id:
        return

    forum_id = e.header("from")
    old_post = mochi.db.row("select * from posts where forum=? and id=?", forum_id, id)
    if not old_post:
        request_resync(forum_id)
        return

    up = count_content(e, "up")
    down = count_content(e, "down")

    now = mochi.time.now()
    mochi.db.execute("update posts set up=?, down=? where id=?", up, down, id)
    mochi.db.execute("update posts set updated=? where id=?", now, id)
    mochi.db.execute("update forums set updated=? where id=?", now, old_post["forum"])
    mochi.db.commit.fire("posts", "update", id)
    # Re-emit with no sender so the post author's tab isn't filtered by
    # on_db_commit's sender=post.member. The owner does not say who voted:
    # nothing here needs it to redraw a count.
    broadcast_websocket(old_post["forum"], {"type": "post/update", "forum": old_post["forum"], "post": id, "sender": ""})

# Received a post edit from forum owner
def event_post_edit_event(e):
    id = e.content("id")
    if not id:
        return

    forum_id = e.header("from")
    old_post = mochi.db.row("select * from posts where forum=? and id=?", forum_id, id)
    if not old_post:
        request_resync(forum_id)
        return

    title = e.content("title")
    body = e.content("body")
    edited = e.content("edited")

    if not mochi.text.valid(title, "name"):
        return
    if not mochi.text.valid(body, "text"):
        return

    now = mochi.time.now()
    sensitive, language = marks_content(e, old_post)
    mochi.db.execute("update posts set title=?, body=?, sensitive=?, language=?, updated=?, edited=? where id=?",
        title, body, sensitive, language, now, edited_clean(edited), id)
    mentions = mention_ids(e.content("mentions"))
    if mentions != None:
        mochi.db.execute("update posts set mentions=? where id=?", mention_stored(mentions), id)
    if e.content("url") != None:
        card = link_content(e)
        mochi.db.execute("update posts set url=?, thumbnail=?, embed=? where id=?", card[0], card[1], card[2], id)

    # Update attachments from event. Anchors that pointed at an attachment
    # the edit removed become plain comments here too, matching the owner.
    if attachments_replace(e, id, "object"):
        comment_anchors_prune(id, old_post["forum"])

    mochi.db.execute("update forums set updated=? where id=?", now, old_post["forum"])

    mochi.db.commit.fire("posts", "update", id)

# Received a post delete from forum owner
def event_post_delete_event(e):
    id = e.content("id")
    if not id:
        return

    forum_id = e.header("from")
    old_post = mochi.db.row("select * from posts where forum=? and id=?", forum_id, id)
    if not old_post:
        return

    post_purge(old_post["forum"], id, old_post["member"])

# Received a forum deletion, or our removal from it, from the owner (we are a
# member). Purge the whole local replica so a deleted forum stops lingering as
# live rows. Scoped to a forum we actually subscribe to (server set) so a peer
# can't make us drop a forum we own, nor one addressed by a spoofed id we don't
# hold: the target is the claim-verified sender, never a content field.
def event_forum_delete_event(e):
    forum_id = e.header("from")
    row = mochi.db.row("select id, name, server from forums where id=?", forum_id)
    if not row or not row["server"]:
        return
    forum_drop(forum_id)
    rss_tokens_revoke(forum_id)
    # The same teardown serves a removal (member_drop sends it with a reason),
    # so a member on an older release still purges. The reason is the owner's
    # word and decides only what the page and the notification say.
    removed = e.content("reason") == "removed"
    fp = forum_fingerprint(forum_id)
    if fp:
        mochi.websocket.write(fp, {"type": "forum/removed" if removed else "forum/deleted", "forum": forum_id})
    # Its notifications point at rows that no longer exist.
    mochi.service.call("notifications", "delete/object", forum_id)
    if removed:
        notify("member/removed", forum_id, mochi.app.label("notifications.title.removed", forum=row["name"]), mochi.app.label("notifications.body.removed"), "/forums/", event_id="member/removed:" + forum_id)

# Received a post vote from member (we are forum owner)
def event_post_vote_event(e):
    post_id = e.content("post")
    if not post_id:
        return

    # Bound to the forum the vote was sent to, as post_vote binds its route:
    # found by id alone, a vote addressed to one forum landed on another's post.
    forum = get_forum(e.header("to"))
    if not forum:
        return
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        return

    sender_id = e.header("from")
    if not check_event_access(sender_id, forum["id"], "vote"):
        return
    # A banned sender keeps their vote grant; drop their vote (muted may vote).
    if check_restriction(forum["id"], sender_id, "vote"):
        return

    vote = e.content("vote")
    # Handle "none" as vote removal
    if vote == "none":
        vote = ""
    if vote not in ["up", "down", ""]:
        return

    # Upsert / delete the voter's row, then derive the new counts from
    # the votes log. See action_post_vote owner branch for the
    # replication rationale.
    if vote == "":
        mochi.db.execute("delete from votes where post=? and comment='' and voter=?", post_id, sender_id)
    else:
        mochi.db.execute("replace into votes ( forum, post, comment, voter, vote ) values ( ?, ?, '', ?, ? )",
            forum["id"], post_id, sender_id, vote)
    recount_post_votes(post_id)

    now = mochi.time.now()
    mochi.db.execute("update posts set updated=? where id=?", now, post_id)
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
    mochi.db.commit.fire("posts", "update", post_id)

    # Broadcast the new counts to all members, the voter too, whose copy takes
    # them from here: skipping the voter would name them in the payload.
    updated_post = mochi.db.row("select up, down from posts where id=?", post_id)
    broadcast_event(forum["id"], "post/update",
        {"id": post_id, "up": updated_post["up"], "down": updated_post["down"]})
    broadcast_websocket(forum["id"], {"type": "post/update", "forum": forum["id"], "post": post_id, "sender": sender_id})

# Handle tag add event from forum owner
def event_tag_add(e):
    forum = get_forum(e.header("from"))
    if not forum:
        return
    tag_land(forum["id"], e.content("object"), {"id": e.content("id"), "label": e.content("label"), "qid": e.content("qid"), "relevance": e.content("relevance"), "source": e.content("source")})

# Handle tag remove event from forum owner
def event_tag_remove(e):
    forum_id = e.header("from")
    forum = get_forum(forum_id)
    if not forum:
        return
    tag_id = e.content("id")
    object_id = e.content("object")
    if not mochi.text.valid(tag_id, "id") or not mochi.text.valid(object_id, "id"):
        return
    # Only the tag of the object named, and only an object of the sending
    # forum, so another forum can't remove this forum's tags from your replica
    # (cross-forum tampering), nor an answer to one tag request another tag.
    mochi.db.execute("delete from tags where id=? and object=? and (object in (select id from posts where forum=?) or object in (select id from comments where forum=?))", tag_id, object_id, forum["id"], forum["id"])
    broadcast_websocket(forum_id, {"type": "tag/remove", "forum": forum_id, "post": object_id, "tag": tag_id})

# A member's request to tag a post of a forum we own. Its author or a
# moderator may, as on the owner's own page; the tag is stored under the id
# the member gave it, so their copy and every other member's agree, and goes
# to the members. A refused one is answered with its removal, which clears the
# member's copy, as a refused edit is answered with the post as it stands.
def event_tag_add_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return
    sender = e.header("from")
    tag_id = e.content("id")
    post_id = e.content("object")
    if not mochi.text.valid(tag_id, "id") or not mochi.text.valid(post_id, "id"):
        return
    label = validate_tag(e.content("label"))
    held = mochi.db.row("select object, label from tags where id=?", tag_id)
    if held and held["object"] == post_id and held["label"] == label:
        return  # Delivered again: already taken
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if held or not post or not label or not tag_permitted(sender, forum, post):
        tag_answer(forum["id"], sender, "tag/remove", {"id": tag_id, "object": post_id})
        return
    # The post has the label already, under another id: the member's copy
    # takes that one in place of its own.
    existing = mochi.db.row("select id, label, qid, relevance, source from tags where object=? and label=?", post_id, label)
    if existing:
        tag_answer(forum["id"], sender, "tag/remove", {"id": tag_id, "object": post_id})
        tag_answer(forum["id"], sender, "tag/add", {"id": existing["id"], "object": post_id, "label": existing["label"], "qid": existing["qid"], "relevance": existing["relevance"], "source": existing["source"]})
        return
    # A post holds no more than its members may give it, so one author cannot
    # grow it without end on every member's copy.
    if tags_full(post_id, lambda: check_event_access(sender, forum["id"], "moderate")):
        tag_answer(forum["id"], sender, "tag/remove", {"id": tag_id, "object": post_id})
        return
    mochi.db.execute("insert into tags (id, object, label) values (?, ?, ?)", tag_id, post_id, label)
    mochi.db.commit.fire("tags", "insert", tag_id)
    broadcast_event(forum["id"], "tag/add", {"id": tag_id, "object": post_id, "label": label, "source": "manual"}, sender)

# A member's request to remove a tag from a post of a forum we own, ruled on
# as a request to add one is. A refused one is answered with the tag, which
# returns it to the member's copy.
def event_tag_remove_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return
    sender = e.header("from")
    tag_id = e.content("id")
    post_id = e.content("object")
    if not mochi.text.valid(tag_id, "id") or not mochi.text.valid(post_id, "id"):
        return
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    tag = mochi.db.row("select id, label, qid, relevance, source from tags where id=? and object=?", tag_id, post_id)
    if not post or not tag:
        return  # Nothing here to remove, nor to answer the member's copy with
    if not tag_permitted(sender, forum, post):
        tag_answer(forum["id"], sender, "tag/add", {"id": tag_id, "object": post_id, "label": tag["label"], "qid": tag["qid"], "relevance": tag["relevance"], "source": tag["source"]})
        return
    mochi.db.execute("delete from tags where id=? and object=?", tag_id, post_id)
    broadcast_websocket(forum["id"], {"type": "tag/remove", "forum": forum["id"], "post": post_id, "tag": tag_id, "sender": sender})
    broadcast_event(forum["id"], "tag/remove", {"id": tag_id, "object": post_id}, sender)

# Received a subscribe request from member (we are forum owner)
def event_subscribe_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    member_id = e.header("from")
    name = name_strip(e.content("name"))

    if not mochi.text.valid(member_id, "entity"):
        return
    if type(name) != "string" or not mochi.text.valid(name, "name"):
        return

    # Private forums only accept subscribers who already hold view access via
    # an explicit ACL grant. Without this gate any peer that can reach the
    # owner could subscribe and be sent all content - knowing a forum's
    # location (e.g. from a share link) must never grant access.
    if not check_event_access(member_id, forum["id"], "view"):
        return

    # A test's owner registers nobody by their subscribe, so only the schema
    # request can (development "fail/register").
    if not development("fail/register", False) and member_register(forum, member_id, name):
        member_announce(forum, member_id)

    # The subscriber pulls the forum's history itself, in parts, from the
    # schema; nothing is pushed post by post. This answer, sent whether or not
    # they were a member already, tells them the subscription is held, and one
    # whose own pull never completed pulls it then (event_update_event).
    mochi.message.send(
        {"from": forum["id"], "to": member_id, "service": "forums", "event": "update"},
        {"members": mochi.db.row("select count(*) as count from members where forum=?", forum["id"])["count"]}
    )

# member_register(forum, member_id, name) -> bool: adds a subscriber to a forum
# we own, by their subscribe or by their asking for the schema as a subscriber,
# which comes before it is read; whether they were not a member already.
def member_register(forum, member_id, name):
    if mochi.db.exists("select id from members where forum=? and id=?", forum["id"], member_id):
        return False
    mochi.db.execute("insert into members ( forum, id, name, subscribed ) values ( ?, ?, ?, ? ) on conflict ( forum, id ) do update set name=excluded.name, subscribed=excluded.subscribed", forum["id"], member_id, name, mochi.time.now())
    # Record them for replay now rather than waiting for the next post to
    # do it, so a gap before that post can still be healed.
    mochi.broadcast.subscriber.add(forum["id"], member_id)
    return True

# member_announce(forum, member_id) updates the member count and tells the
# other members. It runs a step per member, so the schema runs it after
# answering, not before.
def member_announce(forum, member_id):
    members = mochi.db.rows("select id from members where forum=?", forum["id"])
    mochi.db.execute("update forums set members=?, updated=? where id=?", len(members), mochi.time.now(), forum["id"])
    broadcast_event(forum["id"], "update", {"members": len(members)}, member_id)

# Received an unsubscribe request from member (we are forum owner)
def event_unsubscribe_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    member_id = e.header("from")

    # Leaving is a change to the roster, never to access: the rules naming
    # the sender are the owner's, a block and a cap among them, and stay as
    # the owner set them. Nothing to do for one who is not a member.
    if not mochi.db.exists("select 1 from members where forum=? and id=?", forum["id"], member_id):
        return

    # Remove from members table, then their votes, whose new counts go to
    # those who stay
    mochi.db.execute("delete from members where forum=? and id=?", forum["id"], member_id)
    member_votes_drop(forum["id"], member_id)
    # Stop serving them replay of this forum's stream as well as new posts.
    mochi.broadcast.subscriber.remove(forum["id"], member_id)

    # Update member count and notify remaining members
    members = mochi.db.rows("select id from members where forum=?", forum["id"])
    mochi.db.execute("update forums set members=?, updated=? where id=?", len(members), mochi.time.now(), forum["id"])

    broadcast_event(forum["id"], "update", {"members": len(members)})

# Received a forum update from forum owner
def event_update_event(e):
    forum_id = e.header("from")
    forum = get_forum(forum_id)
    if not forum:
        return

    # Don't update forums we own
    if owned(forum["id"]):
        return

    # Handle name update. Same bounds the owner's own action applies - the wire
    # is not a more trusted source than the form that produced it.
    name = e.content("name")
    if name:
        if not mochi.text.valid(name, "name"):
            return
        mochi.db.execute("update forums set name=?, updated=? where id=?", name, mochi.time.now(), forum_id)
        return

    # Handle banner update
    banner = e.content("banner")
    if banner != None:
        if type(banner) != "string" or len(banner) > 10000:
            return
        mochi.db.execute("update forums set banner=?, updated=? where id=?", banner, mochi.time.now(), forum_id)
        return

    # Handle the community's address: where the forum is published on the
    # fediverse, so a member's server publishes to it (phase 20).
    address = e.content("address")
    if address != None:
        if type(address) != "string" or (address and not remote_ok(address)):
            return
        mochi.db.execute("update forums set address=?, updated=? where id=?", address, mochi.time.now(), forum_id)
        return

    # Whether the forum is sensitive (phase 21).
    sensitive = e.content("sensitive")
    if sensitive != None:
        mochi.db.execute("update forums set sensitive=?, updated=? where id=?", 1 if sensitive in (1, True, "1") else 0, mochi.time.now(), forum_id)
        return

    # Handle member count update
    members = e.content("members")
    if type(members) != "int" or members < 0:
        return
    mochi.db.execute("update forums set members=?, updated=? where id=?", members, mochi.time.now(), forum_id)
    broadcast_websocket(forum_id, {"type": "forum/update", "forum": forum_id})

    # The owner answers a subscribe with the member count. A subscription whose
    # own pull of the schema never completed - the owner was unreachable when
    # it was made, or its first part was refused - pulls it now, the owner
    # plainly reachable; schema_completed then marks it whole. One whose pull
    # is under way or fails is looked at again (schedule_fill), in case the
    # action running it never finished. An owner
    # from before pulls were the rule pushes its history first, which the pull
    # finds held. One reached through no peer and no server learns the peer
    # the answer came by, so the pull, and every later resync, can reach it.
    if forum["populated"] == 0:
        peer = e.header("peer")
        if not forum["server"] and mochi.text.valid(peer, "peer"):
            mochi.db.execute("update forums set server=? where id=? and server=''", "p2p/" + peer, forum_id)
        if not request_resync(forum_id, defer=False):
            fill_schedule(forum_id)

# MODERATION EVENTS

# Received a post removal request from moderator (we are forum owner)
def event_post_remove_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    post_id = e.content("id")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or post.get("status") == "removed":
        return

    # The reason a moderator's server sends is held to what the owner's own
    # form allows: a string, capped.
    reason = post_status_set(forum["id"], post, "removed", sender, e.content("reason"), sender)

    log_moderation(forum["id"], sender, "remove", "post", post_id, post["member"], reason)
    notify_moderation_action(forum["id"], post["member"], "remove", "post", reason, target_id=post_id)

    broadcast_event(forum["id"], "post/remove", {"id": post_id, "remover": sender, "reason": reason})

# Received a post removal from forum owner
def event_post_remove_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    # Don't update forums we own
    if owned(forum["id"]):
        return

    post = mochi.db.row("select id, status from posts where id=? and forum=?", e.content("id"), forum["id"])
    if not post:
        return
    remover = e.content("remover")
    post_status_set(forum["id"], post, "removed", remover if mochi.text.valid(remover, "author") else "", e.content("reason"))

# Received a post restoration request from moderator (we are forum owner)
def event_post_restore_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    post_id = e.content("id")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or post.get("status") != "removed":
        return

    post_status_set(forum["id"], post, "approved", sender=sender)

    log_moderation(forum["id"], sender, "restore", "post", post_id, post["member"], "")

    # Converge the author's own copy: a restore is the one moderation
    # outcome with no notification, so this is their only signal.
    send_status(forum["id"], post["member"], "post", post_id, "approved")
    broadcast_event(forum["id"], "post/restore", {"id": post_id})

# Received a post restoration from forum owner
def event_post_restore_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    if owned(forum["id"]):
        return

    post_id = e.content("id")
    if not mochi.text.valid(post_id, "id"):
        return
    post = mochi.db.row("select id, status from posts where id=? and forum=?", post_id, forum["id"])
    if not post:
        # A post removed when this replica pulled the forum, which carries
        # approved posts alone, and so never held here. The pull brings it
        # back with its comments, tags and attachments, as for an edit or a
        # vote on a post not held; the restore carries none of them.
        request_resync(forum["id"])
        return
    hold_cancel(forum["id"])
    post_status_set(forum["id"], post, "approved")

# Received a post approval request from moderator (we are forum owner)
def event_post_approve_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    post_id = e.content("id")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or post.get("status") != "pending":
        return

    post_approval(forum, post, sender)

# Received a post lock request from moderator (we are forum owner)
def event_post_lock_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    post_id = e.content("id")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or post.get("locked"):
        return

    now = mochi.time.now()
    mochi.db.execute("update posts set locked=1, updated=? where id=?", now, post_id)
    log_moderation(forum["id"], sender, "lock", "post", post_id, post["member"], "")
    broadcast_event(forum["id"], "post/lock", {"id": post_id, "locked": True})
    broadcast_websocket(forum["id"], {"type": "post/lock", "forum": forum["id"], "post": post_id, "locked": True, "sender": sender})

# Received a post unlock request from moderator (we are forum owner)
def event_post_unlock_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    post_id = e.content("id")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or not post.get("locked"):
        return

    now = mochi.time.now()
    mochi.db.execute("update posts set locked=0, updated=? where id=?", now, post_id)
    log_moderation(forum["id"], sender, "unlock", "post", post_id, post["member"], "")
    broadcast_event(forum["id"], "post/lock", {"id": post_id, "locked": False})
    broadcast_websocket(forum["id"], {"type": "post/lock", "forum": forum["id"], "post": post_id, "locked": False, "sender": sender})

# Received a post lock/unlock from forum owner
def event_post_lock_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    if owned(forum["id"]):
        return

    post_id = e.content("id")
    locked = e.content("locked")
    mochi.db.execute("update posts set locked=? where id=? and forum=?", 1 if locked else 0, post_id, forum["id"])
    broadcast_websocket(forum["id"], {"type": "post/lock", "forum": forum["id"], "post": post_id, "locked": bool(locked)})

# Received a post pin request from moderator (we are forum owner)
def event_post_pin_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    post_id = e.content("id")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or post.get("pinned"):
        return

    mochi.db.execute("update posts set pinned=1 where id=?", post_id)
    log_moderation(forum["id"], sender, "pin", "post", post_id, post["member"], "")
    broadcast_event(forum["id"], "post/pin", {"id": post_id, "pinned": True})
    broadcast_websocket(forum["id"], {"type": "post/pin", "forum": forum["id"], "post": post_id, "pinned": True, "sender": sender})

# Received a post unpin request from moderator (we are forum owner)
def event_post_unpin_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    post_id = e.content("id")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or not post.get("pinned"):
        return

    mochi.db.execute("update posts set pinned=0 where id=?", post_id)
    log_moderation(forum["id"], sender, "unpin", "post", post_id, post["member"], "")
    broadcast_event(forum["id"], "post/pin", {"id": post_id, "pinned": False})
    broadcast_websocket(forum["id"], {"type": "post/pin", "forum": forum["id"], "post": post_id, "pinned": False, "sender": sender})

# Received a post pin/unpin from forum owner
def event_post_pin_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    if owned(forum["id"]):
        return

    post_id = e.content("id")
    pinned = e.content("pinned")
    mochi.db.execute("update posts set pinned=? where id=? and forum=?", 1 if pinned else 0, post_id, forum["id"])
    broadcast_websocket(forum["id"], {"type": "post/pin", "forum": forum["id"], "post": post_id, "pinned": bool(pinned)})

# Received a comment removal request from moderator (we are forum owner)
def event_comment_remove_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    comment_id = e.content("id")
    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment or comment.get("status") == "removed":
        return

    # The reason a moderator's server sends is held to what the owner's own
    # form allows: a string, capped.
    reason = comment_status_set(forum["id"], comment, "removed", sender, e.content("reason"), sender)

    log_moderation(forum["id"], sender, "remove", "comment", comment_id, comment["member"], reason)
    notify_moderation_action(forum["id"], comment["member"], "remove", "comment", reason, target_id=comment_id)

    broadcast_event(forum["id"], "comment/remove", {
        "id": comment_id, "post": comment["post"], "remover": sender, "reason": reason
    })

# Received a comment removal from forum owner
def event_comment_remove_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    if owned(forum["id"]):
        return

    comment = mochi.db.row("select id, post, status from comments where id=? and forum=?", e.content("id"), forum["id"])
    if not comment:
        return
    remover = e.content("remover")
    comment_status_set(forum["id"], comment, "removed", remover if mochi.text.valid(remover, "author") else "", e.content("reason"))

# Received a comment restoration request from moderator (we are forum owner)
def event_comment_restore_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    comment_id = e.content("id")
    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment or comment.get("status") != "removed":
        return

    comment_status_set(forum["id"], comment, "approved", sender=sender)

    log_moderation(forum["id"], sender, "restore", "comment", comment_id, comment["member"], "")

    # Converge the author's own copy: a restore is the one moderation
    # outcome with no notification, so this is their only signal.
    send_status(forum["id"], comment["member"], "comment", comment_id, "approved")
    broadcast_event(forum["id"], "comment/restore", {"id": comment_id, "post": comment["post"]})

# Received a comment restoration from forum owner
def event_comment_restore_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    if owned(forum["id"]):
        return

    comment_id = e.content("id")
    if not mochi.text.valid(comment_id, "id"):
        return
    comment = mochi.db.row("select id, post, status from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment:
        # Never held here, as event_post_restore_event finds a post: the
        # pull brings it back.
        request_resync(forum["id"])
        return
    hold_cancel(forum["id"])
    comment_status_set(forum["id"], comment, "approved")

# Received a comment approval request from moderator (we are forum owner)
def event_comment_approve_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    comment_id = e.content("id")
    comment = mochi.db.row("select * from comments where id=? and forum=?", comment_id, forum["id"])
    if not comment or comment.get("status") != "pending":
        return

    comment_approval(forum, comment, sender)

# Received a user restriction request from moderator (we are forum owner)
def event_restrict_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        event_answer(e, (404, "errors.forum_not_found"))
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        event_answer(e, (403, "errors.not_allowed_to_moderate"))
        return

    target_user = e.content("user")
    # A restriction names a person; an unvalidated value writes a row that
    # matches nobody, or matches by accident.
    if not restriction_target(target_user):
        event_answer(e, (400, "errors.invalid_user"))
        return
    restriction_type = e.content("type")
    if restriction_type not in ["muted", "banned", "shadowban"]:
        event_answer(e, (400, "errors.invalid_restriction_type"))
        return

    reason = e.content("reason") or ""
    if not mochi.text.valid(reason, "text"):
        reason = ""
    # expires is compared numerically against now() when read back, so store a
    # number or nothing; a string from the wire would compare by SQLite type
    # ordering and never expire.
    expires = e.content("expires")
    if type(expires) == "string":
        expires = int(expires) if mochi.text.valid(expires, "integer") else None
    elif type(expires) not in ["int", "float"]:
        expires = None

    event_answer(e, restriction_set(forum, sender, target_user, restriction_type, reason, expires))

# Received a user restriction from forum owner
def event_user_restrict_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    if owned(forum["id"]):
        return

    # Same validation the owner-side handler applies, and for the same reasons:
    # a restriction names a person, the type drives every read, and expires is
    # compared numerically against now() - a string from the wire would compare
    # by SQLite type ordering and never expire.
    target_user = e.content("user")
    if not restriction_target(target_user):
        return
    restriction_type = e.content("type")
    if restriction_type not in ["muted", "banned", "shadowban"]:
        return
    expires = e.content("expires")
    if type(expires) == "string":
        expires = int(expires) if mochi.text.valid(expires, "integer") else None
    elif type(expires) not in ["int", "float"]:
        expires = None
    now = mochi.time.now()

    mochi.db.execute(
        "replace into restrictions (forum, user, type, reason, moderator, expires, created) values (?, ?, ?, '', '', ?, ?)",
        forum["id"], target_user, restriction_type, expires, now)
    # On the restricted person's own server the owner now answers differently.
    if target_user == e.header("to"):
        permissions_forget(forum["id"])

# Received a user unrestriction request from moderator (we are forum owner)
def event_unrestrict_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        return

    sender = e.header("from")
    if not check_event_access(sender, forum["id"], "moderate"):
        return

    target_user = e.content("user")
    restriction = mochi.db.row("select * from restrictions where forum=? and user=?", forum["id"], target_user)
    if not restriction:
        return

    mochi.db.execute("delete from restrictions where forum=? and user=?", forum["id"], target_user)
    log_moderation(forum["id"], sender, "unrestrict", "user", target_user, None, "")
    # A shadowban was never told its target, nor is its end.
    if restriction["type"] != "shadowban":
        notify_moderation_action(forum["id"], target_user, "unrestrict", "", "", target_id=target_user)

    broadcast_event(forum["id"], "user/unrestrict", {"user": target_user})

# Received a user unrestriction from forum owner
def event_user_unrestrict_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    if owned(forum["id"]):
        return

    target_user = e.content("user")
    mochi.db.execute("delete from restrictions where forum=? and user=?", forum["id"], target_user)
    if target_user == e.header("to"):
        permissions_forget(forum["id"])

# event_answer(e, failure=None) answers an event that came as a request: the
# failure as the error a remote caller localises, or success. One that came as
# a message has no stream to answer on.
def event_answer(e, failure=None):
    if not e.stream:
        return
    if failure:
        e.stream.write({"error": failure[1], "code": failure[0]})
    else:
        e.stream.write({"success": True})

# Received a report submission from user (we are forum owner). Asked as a
# request, it answers what became of the report.
def event_report_submit_event(e):
    forum = get_forum(e.header("to"))
    if not forum:
        event_answer(e, (404, "errors.forum_not_found"))
        return

    sender = e.header("from")
    # Core delivers an unclaimed frame with an empty from, and an empty subject
    # matches the * view grant every public forum carries, so fail closed on
    # it before the access check - as event_subscribe_event does.
    if not mochi.text.valid(sender, "entity"):
        event_answer(e, (403, "errors.not_allowed"))
        return
    # Require view access before accepting a report - a peer that merely knows a
    # target id shouldn't be able to file reports on a private forum. Matches the
    # other owner-path handlers.
    if not check_event_access(sender, forum["id"], "view"):
        event_answer(e, (403, "errors.not_allowed_to_view_this_forum"))
        return
    report_type = e.content("type")
    target = e.content("target")
    reason = e.content("reason")
    # Cap and type-check details with the bound the local report path
    # applies; a non-string peer value would otherwise abort the handler.
    details = e.content("details")
    if type(details) != "string":
        details = ""
    details = cap_text(details)

    if report_type not in ["post", "comment"] or not mochi.text.valid(target, "id"):
        event_answer(e, (400, "errors.invalid_data"))
        return

    if reason not in REPORT_REASONS:
        event_answer(e, (400, "errors.invalid_reason"))
        return

    event_answer(e, report_take(forum, sender, report_type, target, reason, details, member_name(forum["id"], sender)))

# Received a report resolution from forum owner
def event_report_resolve_event(e):
    forum = get_forum(e.header("from"))
    if not forum:
        unsubscribe_stale(e)
        return

    # Don't update forums we own
    if owned(forum["id"]):
        return

    report_id = e.content("id")
    action = e.content("action")
    resolver = e.content("resolver")
    now = mochi.time.now()

    mochi.db.execute(
        "update reports set status='resolved', resolver=?, action=?, resolved=? where id=? and forum=?",
        resolver, action, now, report_id, forum["id"])

# Handle info request for a forum (used by probe for remote forum lookup)
def event_information(e):
    forum_id = e.header("to")

    entity = mochi.entity.info(forum_id)
    if not entity or entity.get("class") != "forum":
        e.stream.write({"error": "errors.forum_not_found"})
        return

    # A private forum's name/fingerprint is only disclosed to a caller with
    # view access - knowing the id (e.g. from a share link) must not reveal it.
    if not check_event_access(e.header("from"), forum_id, "view"):
        e.stream.write({"error": "errors.not_allowed"})
        return

    forum = get_forum(forum_id)
    e.stream.write({
        "id": entity["id"],
        "name": entity["name"],
        "fingerprint": entity.get("fingerprint", forum_fingerprint(forum_id)),
        "privacy": entity.get("privacy", "public"),
        # Where the forum is a community on the fediverse, so a member's
        # server publishes to it (phase 20), and whether it is sensitive.
        "address": (forum or {}).get("address", ""),
        "sensitive": (forum or {}).get("sensitive", 0),
    })

# PARTS
#
# Core decodes at most 10,000 elements in one array and 100 MB on one stream,
# each read within 30 seconds, so a reply holding every comment of a busy forum
# cannot travel as one. A request carrying `part` (a cursor) is answered with
# one bounded part: at most PART_ROWS rows and about PART_BYTES bytes, taken in
# key order from the reply's lists, with `next` naming the cursor of the part
# after it. The last part carries no `next`. A request without `part` gets the
# whole reply, as owners before parts answered every one, and a requester takes
# a reply without the `part` echo as whole.
PART_ROWS = 1000
PART_BYTES = 8388608
# The most parts a requester follows, across a pull's continuations. Core
# allows an app 600 remote calls a minute to one target.
PART_PARTS = 500
# The bytes one attachment row is counted as.
PART_ATTACHMENT = 1024
# The most bytes a cursor key holds. A row whose key is longer could not be
# resumed after, so the owner never pages one.
PART_KEY = 256
# The seconds a schema pull runs, well under the time limit of the event or
# continuation it runs in, before it leaves the rest to a continuation. A
# subscribe, which someone waits on, takes the first part only.
PART_TIME = 60
# The seconds a view gathers for before it refuses a reply it could not finish:
# a page and the Android client give up on a request after 30, and the last
# part asked for may take a while to arrive.
VIEW_TIME = 20
# The most bytes a gathering holds across its parts: what one whole reply could
# carry before parts, so a reply in parts never costs the requester more.
PART_GATHERED = 104857600
# How many times in a row a continuation whose part went unanswered is tried
# again before the pull waits for the next resync.
PART_RETRIES = 3

# development(name, default) -> value: what a test sets for name on a
# development server (mochi.development.value), so a flow can page a small
# forum, throttle or cap without rewriting this file: "parts/rows",
# "parts/time" and "parts/gathered" (PART_*), "views/time" (VIEW_TIME),
# "schema/limit" (SCHEMA_LIMIT), "grants/limit" (ACCESS_GRANTED_LIMIT),
# "reports/limit", "reports/server" and "reports/items" (REPORT_*),
# "parts/key" (PART_KEY, the longest key a part pages), "parts/delay" (the
# seconds before a continuation), "resync/throttle" (RESYNC_THROTTLE). default
# everywhere else, and on a core from before it.
#
# A test also sets the points where it makes a peer hostile or broken, or a
# race land the same way every time, each inert unless set: "fail/schema" (the
# owner refuses every part of its schema), "fail/register" (its subscribe
# registers nobody), "fail/subscribe" (a subscribe's own pull goes
# unanswered), "fail/location" (the directory names no location for a
# forum), "fail/pull" (a pull raises once its first part is in),
# "fail/continue" (a pull that stops short leaves no continuation),
# "parts/short" (a part sends one row fewer than it sized, as a row removed
# between its two reads leaves it), "answers/whole" (the owner answers a
# thread whole, as one before parts), and development_answer and
# development_hold below.
def development(name, default):
    return mochi.development.value(name, default) if hasattr(mochi, "development") else default

# development_answer(name, reply) -> reply, or, where a test sets the
# development value answers/<name>, what a hostile or broken peer would send
# in its place, for a test of the side that reads it. The value is a JSON
# object: "is", the whole answer; "set", fields given these values; "unset",
# fields removed; "add", rows put at the end of the lists so named; "head",
# rows put at their start; "each", fields set on every row of them; "repeat",
# copies of a list's first row with these fields changed, put at its end. A
# name with dots in it ("post.attachments") reaches into the answer. Answered
# here: "schema/first" and "schema/later" (the parts of event_schema), "posts"
# (event_view), "view" (event_post_view) and "queue" (event_moderation_queue).
def development_answer(name, reply):
    text = development("answers/" + name, "")
    if not text:
        return reply
    change = json.decode(text, None)
    if type(change) != "dict":
        return reply
    if "is" in change:
        return change["is"]
    answer = dict(reply) if type(reply) == "dict" else {}
    for path, value in (change.get("set") or {}).items():
        development_place(answer, path, value)
    for path in change.get("unset") or []:
        development_place(answer, path, None, True)
    for path, rows in (change.get("add") or {}).items():
        development_place(answer, path, list(development_found(answer, path) or []) + rows)
    for path, rows in (change.get("head") or {}).items():
        development_place(answer, path, rows + list(development_found(answer, path) or []))
    for path, fields in (change.get("each") or {}).items():
        development_place(answer, path, [development_merged(row, fields) for row in development_found(answer, path) or []])
    for path, copies in (change.get("repeat") or {}).items():
        rows = list(development_found(answer, path) or [])
        if rows:
            development_place(answer, path, rows + [development_merged(rows[0], fields) for fields in copies])
    return answer

# development_found(answer, path) -> what the dotted path names in answer.
def development_found(answer, path):
    node = answer
    for name in path.split("."):
        if type(node) != "dict":
            return None
        node = node.get(name)
    return node

# development_place(answer, path, value, remove) gives the dotted path in
# answer the value, or removes it, copying each dictionary on the way so the
# reply it was copied from is left as it was.
def development_place(answer, path, value, remove=False):
    names = path.split(".")
    node = answer
    for name in names[:-1]:
        child = dict(node.get(name)) if type(node.get(name)) == "dict" else {}
        node[name] = child
        node = child
    if remove:
        node.pop(names[-1], None)
    else:
        node[names[-1]] = value

# development_merged(row, fields) -> a copy of row with fields set, or row as
# it is where it is no dictionary.
def development_merged(row, fields):
    if type(row) != "dict":
        return row
    merged = dict(row)
    merged.update(fields)
    return merged

# development_hold(point, values): where a test sets the development value
# hold/<point>, a hold at that point so a race lands the same way every time.
# The value is a JSON object: "match", values the caller must have (values,
# the point's own, by name) to be held; "when", a query that must also answer
# a row; "run", a statement run once it is held; "fail", raise there (with
# that message, where it is one); "until", a query that answers a row once it
# may go on; "seconds", the most it waits. "arguments" name the values the
# when and until queries take, in order; the statement takes none. Held here:
# "import" (a pull's part, received and not yet imported: forum, part,
# counted from 1) and "purge" (a forum's purge, its attachments cleared and its
# posts and comments not yet deleted: forum, pulled, whether a pull's purge of
# a part it imported).
def development_hold(point, values):
    text = development("hold/" + point, "")
    if not text:
        return
    hold = json.decode(text, None)
    if type(hold) != "dict":
        return
    for name, value in (hold.get("match") or {}).items():
        if values.get(name) != value:
            return
    arguments = [values.get(name) for name in hold.get("arguments") or []]
    if hold.get("when") and not mochi.db.exists(hold["when"], *arguments):
        return
    if hold.get("run"):
        mochi.db.execute(hold["run"])
    if hold.get("fail"):
        development_raise(hold["fail"] if type(hold["fail"]) == "string" else "held at " + point)
    held = mochi.time.now() + hold.get("seconds", 0)
    for _ in range(10000000):
        if mochi.time.now() >= held or (hold.get("until") and mochi.db.exists(hold["until"], *arguments)):
            break
        # A look at the database: each pass takes wall time, not steps.
        mochi.db.exists("select 1 where 0")

# development_raise(why) ends the call in an error, where a test has it fail:
# this file's fail answers a refusal, so the builtin one is out of reach.
def development_raise(why):
    {}[why]

# The newest 100 approved posts, which the schema carries.
SCHEMA_LIMIT = 100

# A pull's window: {"floor": created}, the owner's SCHEMA_LIMIT newest approved
# posts and any as new, or {"whole": True}, every approved post of a forum with
# fewer. The owner fixes it on the first part and every reply names it; the
# requester asks each later part for the same one. Worked out again for each
# part, a post that left the window while the pull ran lost its comments and
# tags from the parts after, and a short list could not say whether it was the
# whole forum.
SCHEMA_WHOLE = "select id from posts where forum=? and status='approved'"
SCHEMA_FLOOR = SCHEMA_WHOLE + " and created>=?"

# schema_window(forum_id, asked) -> the window a part reads: asked, a window a
# requester names, or the forum's own now when it names none. None when asked
# is not a window.
def schema_window(forum_id, asked=None):
    if asked != None:
        return schema_named(asked)
    row = mochi.db.row("select created from posts where forum=? and status='approved' order by created desc limit 1 offset ?", forum_id, development("schema/limit", SCHEMA_LIMIT) - 1)
    if row:
        return {"floor": int(row["created"])}
    return {"whole": True}

# schema_named(value) -> value as a window, or None when it is not one.
def schema_named(value):
    if type(value) != "dict" or len(value) != 1:
        return None
    if value.get("whole") == True:
        return {"whole": True}
    floor = value.get("floor")
    if type(floor) == "float" and floor == int(floor):
        floor = int(floor)
    if type(floor) == "int" and floor >= 0:
        return {"floor": floor}
    return None

# A row's record as a member is sent it: none while a submit only claims it.
SCHEMA_REMOTE = "case when claim='' then remote else '' end as remote"

# schema_specs(window) -> the lists a reply pages, read within window: the
# columns a part sends, the rows it reads (bound by the caller's scope
# arguments, schema_scopes), the key it is ordered and resumed by, what a row
# costs in bytes beyond a fixed allowance, and an optional grouping.
def schema_specs(window):
    clause = SCHEMA_WHOLE if window.get("whole") else SCHEMA_FLOOR
    return {
        "posts": {"columns": "id, member, name, title, body, up, down, comments, created, updated, edited, " + SCHEMA_REMOTE + ", url, thumbnail, embed, sensitive, language, mentions", "source": "posts where forum=? and status='approved' and id in (" + clause + ")", "keys": ["id"], "size": "length(cast(title as blob)) + length(cast(body as blob)) + length(cast(url as blob)) + length(cast(embed as blob))"},
        "comments": {"columns": "id, post, parent, member, name, body, up, down, created, edited, attachment, " + SCHEMA_REMOTE + ", mentions", "source": "comments where forum=? and status='approved' and post in (" + clause + ")", "keys": ["id"], "size": "length(cast(body as blob))"},
        "tags": {"columns": "id, object, label, qid, relevance, source", "source": "tags where object in (" + clause + ")", "keys": ["id"], "size": "length(cast(label as blob))"},
    }

# schema_scopes(forum_id, window) -> the scope arguments of schema_specs(window).
def schema_scopes(forum_id, window):
    within = [forum_id] if window.get("whole") else [forum_id, window["floor"]]
    return {"posts": [forum_id] + within, "comments": [forum_id] + within, "tags": within}

# The lists and keys of every window, which a cursor is checked against.
SCHEMA_SPECS = schema_specs({"whole": True})
SCHEMA_ORDER = ["posts", "comments", "tags"]
# The cursor of a schema's first part.
SCHEMA_START = {"list": "posts", "after": []}

# A post's thread for post/view: every comment, or for a requester who does
# not moderate, the approved ones and their own pending.
THREAD_SPECS = {"comments": {"columns": "*", "source": "comments where forum=? and post=?", "keys": ["id"], "size": "length(cast(body as blob))"}}
THREAD_VISIBLE = {"comments": {"columns": "*", "source": "comments where forum=? and post=? and " + SEEN, "keys": ["id"], "size": "length(cast(body as blob))"}}

# The moderation queue: pending posts and comments, and pending reports grouped
# by what they report.
QUEUE_SPECS = {
    "posts": {"columns": "id, forum, title, body, member, name, created", "source": "posts where forum=? and status='pending'", "keys": ["id"], "size": "length(cast(title as blob)) + length(cast(body as blob))"},
    "comments": {"columns": "id, body, post, member, name, created, attachment", "source": "comments where forum=? and status='pending'", "keys": ["id"], "size": "length(cast(body as blob))"},
    "reports": {"columns": "type, target, author, reason, min(id) as id, min(details) as details, min(reporter) as reporter, min(created) as created, count(*) as count", "source": "reports where forum=? and status='pending'", "keys": ["type", "target"], "size": "0", "group": "type, target"},
}
QUEUE_ORDER = ["posts", "comments", "reports"]

RESTRICTION_SPECS = {"restrictions": {"columns": "*", "source": "restrictions where forum=?", "keys": ["user"], "size": "length(cast(reason as blob))"}}

# part_cursor(value, specs) -> bool: whether value is a part cursor: the list
# the part starts in, and the key of the last row already sent from it (empty
# at the start of the list).
def part_cursor(value, specs):
    if type(value) != "dict" or len(value) != 2:
        return False
    name = value.get("list")
    if type(name) != "string" or name not in specs:
        return False
    after = value.get("after")
    if type(after) not in ["list", "tuple"]:
        return False
    if after and len(after) != len(specs[name]["keys"]):
        return False
    for key in after:
        if type(key) != "string" or len(key) > PART_KEY:
            return False
    return True

# part_compare(keys, values, last) -> (condition, args): rows whose key sorts
# after values, or, with last, at or before them.
def part_compare(keys, values, last=False):
    clauses = []
    args = []
    for index in range(len(keys)):
        terms = []
        for earlier in range(index):
            terms.append(keys[earlier] + "=?")
            args.append(values[earlier])
        final = index == len(keys) - 1
        terms.append(keys[index] + ("<=?" if last and final else ("<?" if last else ">?")))
        args.append(values[index])
        clauses.append("(" + " and ".join(terms) + ")")
    return "(" + " or ".join(clauses) + ")", args

# part_window(sizes, budget) -> how many of sizes (rows in key order, each with
# its size in bytes) fit the part, charging them to the budget. The part's
# first row always fits, so a row larger than the byte budget travels alone.
def part_window(sizes, budget):
    count = 0
    for row in sizes:
        if budget["rows"] <= 0:
            break
        if budget["taken"] > 0 and row["size"] > budget["bytes"]:
            break
        budget["rows"] -= 1
        budget["bytes"] -= row["size"]
        budget["taken"] += 1
        count += 1
    return count

# part_list(spec, scope, after, budget) -> (rows, key): one list's share of a
# part, and the key to resume it from, or None when the list is done. The
# resume key is the last row sent, not the last row sized, so a row written
# between the two queries is never stepped over, and the list is done only when
# every row sized was sent. A row whose key a cursor cannot carry is never paged.
def part_list(spec, scope, after, budget):
    if budget["rows"] <= 0:
        return [], list(after)
    beyond, beyond_args = ("1=1", []) if not after else part_compare(spec["keys"], after)
    fits = " and ".join(["length(cast(" + k + " as blob))<=?" for k in spec["keys"]])
    fits_args = [development("parts/key", PART_KEY)] * len(spec["keys"])
    order = ", ".join(spec["keys"])
    group = (" group by " + spec["group"]) if spec.get("group") else ""
    sizes = mochi.db.rows("select " + order + ", 64 + " + spec["size"] + " as size from " + spec["source"] + " and " + beyond + " and " + fits + group + " order by " + order + " limit ?", *(scope + beyond_args + fits_args + [budget["rows"] + 1])) or []
    count = part_window(sizes, budget)
    rows = []
    if count:
        upto, upto_args = part_compare(spec["keys"], [sizes[count - 1][k] for k in spec["keys"]], True)
        rows = list(mochi.db.rows("select " + spec["columns"] + " from " + spec["source"] + " and " + beyond + " and " + upto + " and " + fits + group + " order by " + order + " limit ?", *(scope + beyond_args + upto_args + fits_args + [max(count - 1, 1) if development("parts/short", False) else count])) or [])
    if count >= len(sizes) and len(rows) >= count:
        return rows, None
    if rows:
        return rows, [str(rows[-1][k]) for k in spec["keys"]]
    if count:
        return rows, [str(sizes[count - 1][k]) for k in spec["keys"]]
    return rows, list(after)

# part_budget() -> what one part may still hold.
def part_budget():
    return {"rows": development("parts/rows", PART_ROWS), "bytes": PART_BYTES, "taken": 0}

# part_take(specs, order, scopes, cursor, budget) -> (lists, next): one bounded
# part from cursor on, the lists taken in order, and the cursor of the part
# after it, or None after the last. scopes holds each list's scope arguments.
def part_take(specs, order, scopes, cursor, budget):
    lists = {}
    for name in order:
        lists[name] = []
    after = list(cursor["after"])
    for name in order[order.index(cursor["list"]):]:
        rows, last = part_list(specs[name], scopes[name], after, budget)
        lists[name] = rows
        if last != None:
            return lists, {"list": name, "after": last}
        after = []
    return lists, None

# part_attach(rows, forum_id, budget, kind) gives each row, a post ("object")
# or a comment ("comment"), its attachments, charged to the bytes left, and
# answers the rows that fit: a row whose attachments overrun them waits for the
# next part, and the cursor is then that row's.
def part_attach(rows, forum_id, budget, kind, anchored=False):
    kept = []
    for row in rows:
        attachments = (attachment_list(row["id"], forum_id, kind=kind) or [])[:attachment_object_maximum]
        cost = PART_ATTACHMENT * len(attachments)
        if kept and cost > budget["bytes"]:
            break
        budget["bytes"] -= cost
        row["attachments"] = attachments
        if anchored:
            row["attachment_name"] = comment_anchor_name(row)
        kept.append(row)
    return kept

# part_bounded(reply, order) -> whether a part holds no more rows than a part
# may, across all its lists.
def part_bounded(reply, order):
    rows = 0
    for name in order:
        value = reply.get(name)
        if value != None and type(value) not in ["list", "tuple"]:
            return False
        rows += len(value or [])
    return rows <= development("parts/rows", PART_ROWS)

# part_gather(forum_id, event, content, peer, specs, order, budget) -> (reply,
# lists, complete): asks the forum's owner for event part by part and gathers
# each list across the parts. reply is the first answer: an error, or for an
# owner that predates parts the whole reply, with lists None. A gathering that
# runs past budget seconds or holds more than PART_GATHERED bytes stops,
# incomplete.
def part_gather(forum_id, event, content, peer, specs, order, budget):
    gathered = {}
    for name in order:
        gathered[name] = []
    part = {"list": order[0], "after": []}
    first = None
    started = mochi.time.now()
    held = 0
    for _ in range(PART_PARTS):
        if first != None and mochi.time.now() - started >= budget:
            return first, gathered, False
        reply = mochi.remote.request(forum_id, "forums", event, dict(content, part=part), peer)
        if type(reply) != "dict" or reply.get("error"):
            if first == None:
                return reply if type(reply) == "dict" else {"error": "errors.remote", "code": 502}, None, False
            return first, gathered, False
        if first == None:
            first = reply
            if reply.get("part") == None:
                return reply, None, True
        if reply.get("part") == None or not part_bounded(reply, order):
            return first, gathered, False
        held += len(str(reply))
        if held > development("parts/gathered", PART_GATHERED):
            return first, gathered, False
        for name in order:
            gathered[name].extend(reply.get(name) or [])
        part = reply.get("next")
        if part == None:
            return first, gathered, True
        if not part_cursor(part, specs):
            return first, gathered, False
    return first, gathered, False

# Return full forum content for reliable subscription sync
def event_schema(e):
    forum_id = e.header("to")
    entity = mochi.entity.info(forum_id)
    if not entity or entity.get("class") != "forum":
        e.stream.write({"error": "errors.forum_not_found"})
        return

    # A private forum's full content (posts/comments) is only served to a
    # caller who holds view access. Any peer can invoke this event directly
    # with the forum id, so gating registration (event_subscribe_event) is
    # not enough - the content dump itself must check the caller.
    if not check_event_access(e.header("from"), forum_id, "view"):
        e.stream.write({"error": "errors.not_allowed"})
        return

    # One part of the schema. The gate above runs for every part, so a peer
    # that loses view access stops at its next part; the part echoes its
    # cursor, which tells the requester the reply is held to PART_ROWS. Tags
    # are those of the posts carried, which are all a member can apply.
    part = e.content("part")
    if part != None:
        # A test's owner refuses every part (development "fail/schema").
        if development("fail/schema", False) or not part_cursor(part, SCHEMA_SPECS):
            e.stream.write({"error": "errors.invalid_data"})
            return
        # A subscriber asking for the first part names itself (register), and
        # is registered before the part is read: every change after the read
        # then reaches it by broadcast, and none falls between the read and
        # the subscribe that follows it.
        register = e.content("register")
        joined = None
        if part["list"] == SCHEMA_START["list"] and not part["after"] and type(register) == "dict" and type(register.get("name")) == "string" and mochi.text.valid(register["name"], "name"):
            forum = get_forum(forum_id)
            requester = e.header("from")
            if forum and forum["id"] == forum_id and mochi.text.valid(requester, "entity") and member_register(forum, requester, name_strip(register["name"])):
                joined = forum
        window = schema_window(forum_id, e.content("window"))
        if window == None:
            e.stream.write({"error": "errors.invalid_data"})
            return
        budget = part_budget()
        lists, next = part_take(schema_specs(window), SCHEMA_ORDER, schema_scopes(forum_id, window), part, budget)
        for name in ["posts", "comments"]:
            rows = lists[name]
            lists[name] = part_attach(rows, forum_id, budget, "comment" if name == "comments" else "object")
            if len(lists[name]) < len(rows):
                # Trimmed for their attachments: what follows waits too.
                next = {"list": name, "after": [lists[name][-1]["id"]]}
                if name == "posts":
                    lists["comments"] = []
                lists["tags"] = []
                break
        reply = {"part": part, "window": window}
        reply.update(lists)
        if next:
            reply["next"] = next
        e.stream.write(development_answer("schema/later" if part["after"] else "schema/first", reply))
        if joined:
            member_announce(joined, e.header("from"))
        return

    # Approved content only: insert_forum_schema stores every dumped row as
    # status='approved' (the payload carries no status), so pending and removed
    # content must never enter a member's replica. Moderators fetch pending
    # content via the moderation queue.
    posts = mochi.db.rows(
        "select id, member, name, title, body, up, down, comments, created, updated, edited, remote, url, thumbnail, embed, sensitive, language, mentions from posts where forum=? and status='approved' order by created desc limit 100",
        forum_id
    ) or []

    # Fetch comments for all returned posts
    post_ids = [p["id"] for p in posts]
    comments = []
    for pid in post_ids:
        rows = mochi.db.rows(
            "select id, post, parent, member, name, body, up, down, created, edited, attachment, remote, mentions from comments where forum=? and post=? and status='approved' order by created",
            forum_id, pid
        ) or []
        for r in rows:
            comments.append(r)

    tags = mochi.db.rows("select id, object, label, qid, relevance, source from tags where object in (select id from posts where forum=? and status='approved')", forum_id) or []

    # Inline attachment metadata: the schema is the only way a subscriber gets a
    # post's history. Metadata only — files still fetch on demand from the owner.
    for p in posts:
        atts = attachment_list(p["id"], forum_id)
        if atts:
            p["attachments"] = atts
    for c in comments:
        atts = attachment_list(c["id"], forum_id, kind="comment")
        if atts:
            c["attachments"] = atts

    e.stream.write({
        "posts": posts,
        "comments": comments,
        "tags": tags,
    })

# schema_fetch(forum_id, peer, part, name, window) -> one part of the owner's
# schema, asked for as a subscriber of that name when one is given, read within
# window, the pull's (schema_window), when one is given. An owner that predates
# parts ignores `part` and answers the whole schema, which carries no `next` and
# so is complete on its own.
def schema_fetch(forum_id, peer, part, name=None, window=None):
    content = {"part": part}
    if name:
        content["register"] = {"name": name}
    if window:
        content["window"] = window
    return mochi.remote.request(forum_id, "forums", "schema", content, peer)

# insert_forum_schema(forum_id, schema, peer, started, parts, budget) imports
# schema, a part of the owner's schema already received, then pulls and imports
# the parts after it until budget seconds have passed since started; parts
# counts the parts the pull took before this one. True when the last part
# arrived. A subscribe passes a budget of 0, so it imports the first part and
# answers; a pull that runs out of time is continued by schedule_schema, and
# one whose part goes unanswered is tried again a few times; one that breaks a
# bound leaves the parts before it in place for the next resync, which imports
# idempotently. A pull of a forum dropped while it ran stops, with no
# continuation, and purges what it imported after the drop's own purge.
# held is what the replica held when the pull began, in the call that began it;
# a continuation passes None and reads what is left of it from holdings. pull is
# the pull's id, "" for one that prunes nothing. window is the pull's window,
# which a continuation passes and the call that began it takes from the first
# part; a pull prunes only while every part names it, so an owner that predates
# windows, or a part read within another, leaves the replica as it is.
def insert_forum_schema(forum_id, schema, peer=None, started=None, parts=0, budget=None, held=None, pull="", window=None):
    if started == None:
        started = mochi.time.now()
    if budget == None:
        budget = development("parts/time", PART_TIME)
    named = hold_named()
    if window == None and type(schema) == "dict":
        window = schema_named(schema.get("window"))
    for _ in range(PART_PARTS):
        if parts >= PART_PARTS:
            break
        parts += 1
        if type(schema) != "dict" or schema.get("error"):
            hold_end(forum_id, pull)
            return False
        # A reply with no echo after the first is no part of this pull: taken
        # as a whole schema, it would end the pull with the lists unread.
        if parts > 1 and schema.get("part") == None:
            hold_end(forum_id, pull)
            return False
        if schema.get("part") != None and not part_bounded(schema, SCHEMA_ORDER):
            hold_end(forum_id, pull)
            return False
        if pull and (window == None or schema_named(schema.get("window")) != window):
            hold_end(forum_id, pull)
            pull = ""
        development_hold("import", {"forum": forum_id, "part": parts})
        hold_name(named, schema)
        schema_import(forum_id, schema)
        # Checked after every import, so also before every fetch the loop makes:
        # schedule_schema checks before the fetch a continuation makes.
        if not schema_held(forum_id):
            purge_forum_rows(forum_id, schema)
            return False
        next = schema.get("next")
        if next == None:
            hold_prune(forum_id, named, held, pull, window)
            hold_end(forum_id, pull)
            return True
        if not part_cursor(next, SCHEMA_SPECS):
            hold_end(forum_id, pull)
            return False
        # A test's pull dies here, as the time limit of the call it runs in
        # would end it (development "fail/pull").
        if development("fail/pull", False):
            development_raise("the pull ends after its first part")
        if mochi.time.now() - started >= budget:
            hold_keep(forum_id, named, held, pull)
            schema_resume(forum_id, "stopped", next, parts, pull=pull, window=window)
            return False
        mochi.db.execute("update forums set synced=? where id=?", mochi.time.now(), forum_id)
        schema = schema_fetch(forum_id, peer, next, window=window)
        if type(schema) != "dict" or schema.get("error"):
            hold_keep(forum_id, named, held, pull)
            schema_resume(forum_id, schema_outcome(schema), next, parts, pull=pull, window=window)
            return False
    # PART_PARTS parts and no end: the pull stops for good.
    hold_end(forum_id, pull)
    return False

# schema_held(forum_id) -> whether the forum is still held here. Every path that
# drops a forum deletes its forums row before the rows it holds, so a part a
# pull imports after that path's purge is seen here and purged in turn.
def schema_held(forum_id):
    return mochi.db.exists("select 1 from forums where id=?", forum_id)

# schema_outcome(reply) -> "unanswered" when a part could not be fetched at all,
# "failed" when the owner answered with a refusal.
def schema_outcome(reply):
    return "unanswered" if type(reply) != "dict" or reply.get("transport") else "failed"

# schema_resume(forum_id, outcome, cursor, parts, attempt, pull, window) leaves
# the rest of a pull that stopped short to a continuation, which reads within
# the same window: at once when its time ran out, and after a pause when a part
# went unanswered, PART_RETRIES times in a row at most. A pull the owner refused
# waits for the next resync.
def schema_resume(forum_id, outcome, cursor, parts, attempt=0, pull="", window=None):
    data = {"forum": forum_id, "cursor": cursor, "parts": parts, "pull": pull}
    if window:
        data["window"] = window
    if outcome == "stopped":
        data["attempt"] = 0
        # A test holds the continuation back ("parts/delay"), or leaves none
        # ("fail/continue").
        if not development("fail/continue", False):
            mochi.schedule.after("schedule_schema", data, development("parts/delay", 0))
    elif outcome == "unanswered" and attempt < PART_RETRIES:
        data["attempt"] = attempt + 1
        mochi.schedule.after("schedule_schema", data, 60 * (attempt + 1) * (attempt + 1))
    else:
        hold_end(forum_id, pull)

# schedule_schema(e): a continuation of a pull schema_resume left, taking the
# parts from its cursor on, within its own time.
def schedule_schema(e):
    if e.source != "schedule":
        return
    forum_id = e.data.get("forum", "")
    cursor = e.data.get("cursor")
    if not mochi.text.valid(forum_id, "entity") or not part_cursor(cursor, SCHEMA_SPECS):
        return
    row = mochi.db.row("select server from forums where id=?", forum_id)
    if not row or not row["server"]:
        return
    parts = number(e.data.get("parts", 0))
    attempt = number(e.data.get("attempt", 0))
    # A continuation of a pull since replaced, or of one before pulls pruned,
    # still lands its parts but prunes nothing.
    pull = e.data.get("pull")
    if type(pull) != "string" or not hold_current(forum_id, pull):
        pull = ""
    # One with no window, of an owner that names none, prunes nothing.
    window = schema_named(e.data.get("window"))
    if window == None:
        pull = ""
    started = mochi.time.now()
    mochi.db.execute("update forums set synced=? where id=?", started, forum_id)
    peer = mochi.remote.peer(row["server"])
    schema = schema_fetch(forum_id, peer, cursor, window=window)
    if type(schema) != "dict" or schema.get("error"):
        schema_resume(forum_id, schema_outcome(schema), cursor, parts, attempt, pull, window)
        return
    if insert_forum_schema(forum_id, schema, peer, started, parts, pull=pull, window=window):
        schema_completed(forum_id)

# holdings_schema_create: what a pull of a forum held here may still prune once
# its last part lands, kept between the calls a pull runs across (hold_keep).
# Each pull has a row ('', '') while it is the forum's own, and a row
# ('', HOLD_PRUNE) while it may still prune.
def holdings_schema_create():
    mochi.db.execute("create table if not exists holdings ( forum text not null, pull text not null, list text not null, key text not null, primary key ( forum, pull, list, key ) )")

# The lists a pull reconciles, the key of its permission to prune, and how many
# keys one statement writes or strikes out.
HOLD_LISTS = ["posts", "comments", "tags"]
HOLD_PRUNE = "prune"
HOLD_BATCH = 500

# hold_begin(forum_id) -> the id of a new pull of the replica, which may prune.
# Written only while the replica is held, so a pull that begins beside a purge
# has no rows and prunes nothing.
def hold_begin(forum_id):
    pull = mochi.uid()
    for key in ["", HOLD_PRUNE]:
        mochi.db.execute("insert or ignore into holdings (forum, pull, list, key) select ?, ?, '', ? where exists (select 1 from forums where id=? and server!='')", forum_id, pull, key, forum_id)
    return pull

# hold_claim(forum_id, pull): a pull whose first part has arrived replaces every
# pull of the replica before it, whose continuations then prune nothing.
def hold_claim(forum_id, pull):
    mochi.db.execute("delete from holdings where forum=? and pull!=?", forum_id, pull)

# hold_end(forum_id, pull): a pull that finished, or stopped for good, leaves no
# rows behind.
def hold_end(forum_id, pull):
    if pull:
        mochi.db.execute("delete from holdings where forum=? and pull=?", forum_id, pull)

# hold_current(forum_id, pull) -> whether the pull is still the replica's own.
def hold_current(forum_id, pull):
    return pull != "" and mochi.db.exists("select 1 from holdings where forum=? and pull=? and list='' and key=''", forum_id, pull)

# hold_permitted(forum_id, pull) -> whether the pull may still prune.
def hold_permitted(forum_id, pull):
    return pull != "" and mochi.db.exists("select 1 from holdings where forum=? and pull=? and list='' and key=?", forum_id, pull, HOLD_PRUNE)

# hold_cancel(forum_id): a live event brings a row back, so a pull under way
# prunes nothing. Otherwise the owner removes a row the pull held, a part is
# read without it, the owner restores it, and the last part's prune deletes a
# row the owner holds. What the owner deleted meanwhile waits for the next pull.
def hold_cancel(forum_id):
    mochi.db.execute("delete from holdings where forum=? and key!=''", forum_id)

# hold_snapshot(forum_id) -> the rows the replica holds of the forum, keyed by
# id under HOLD_LISTS: the rows a complete pull may prune. A tag is held only on
# a post, as the dump carries no other.
def hold_snapshot(forum_id):
    held = {"posts": {}, "comments": {}, "tags": {}}
    for row in mochi.db.rows("select id from posts where forum=?", forum_id) or []:
        held["posts"][row["id"]] = True
    for row in mochi.db.rows("select id from comments where forum=?", forum_id) or []:
        held["comments"][row["id"]] = True
    for row in mochi.db.rows("select t.id as id from tags t join posts p on p.id=t.object where p.forum=?", forum_id) or []:
        held["tags"][row["id"]] = True
    return held

# hold_named() -> what one call of a pull has named: the ids of each list, and
# the id of every post the window listed, well formed or not.
def hold_named():
    return {"posts": {}, "comments": {}, "tags": {}, "listed": {}}

# hold_name(named, schema) records what one part, or a whole schema, names. A
# row whose id is not one names nothing, so a malformed copy the replica took
# before ids were checked is pruned rather than kept by it.
def hold_name(named, schema):
    for p in (schema.get("posts") or []):
        if type(p) != "dict" or type(p.get("id")) != "string":
            continue
        named["listed"][p["id"]] = True
        if mochi.text.valid(p["id"], "id"):
            named["posts"][p["id"]] = True
    for name in ["comments", "tags"]:
        for row in (schema.get(name) or []):
            if type(row) == "dict" and type(row.get("id")) == "string" and mochi.text.valid(row["id"], "id"):
                named[name][row["id"]] = True

# hold_keep(forum_id, named, held, pull) records, as a pull hands the rest to a
# continuation, what its last part may still prune. The call that began the
# pull writes the rows the replica held before it that no part so far named; a
# continuation strikes out the rows its own parts named. Both add the posts the
# window listed. Written only while the pull may still prune.
def hold_keep(forum_id, named, held, pull):
    if not hold_permitted(forum_id, pull):
        return
    rows = [["listed", id] for id in named["listed"]]
    if held != None:
        for name in HOLD_LISTS:
            for id in held[name]:
                if id not in named[name]:
                    rows.append([name, id])
    else:
        for name in HOLD_LISTS:
            ids = list(named[name].keys())
            for start in range(0, len(ids), HOLD_BATCH):
                batch = ids[start:start + HOLD_BATCH]
                mochi.db.execute("delete from holdings where forum=? and pull=? and list=? and key in (" + ", ".join(["?"] * len(batch)) + ")", [forum_id, pull, name] + batch)
    for start in range(0, len(rows), HOLD_BATCH):
        batch = rows[start:start + HOLD_BATCH]
        mochi.db.execute("insert or ignore into holdings (forum, pull, list, key) select ?, ?, column1, column2 from (values " + ", ".join(["(?, ?)"] * len(batch)) + ") where exists (select 1 from holdings where forum=? and pull=? and list='' and key=?)", [forum_id, pull] + [value for row in batch for value in row] + [forum_id, pull, HOLD_PRUNE])

# hold_kept(forum_id, pull) -> (held, listed): what earlier calls of the pull
# left it to prune, and the posts they listed.
def hold_kept(forum_id, pull):
    held = {"posts": {}, "comments": {}, "tags": {}}
    listed = {}
    for row in mochi.db.rows("select list, key from holdings where forum=? and pull=? and list!=''", forum_id, pull) or []:
        if row["list"] in held:
            held[row["list"]][row["key"]] = True
        elif row["list"] == "listed":
            listed[row["key"]] = True
    return held, listed

# hold_prune(forum_id, named, held, pull, window): the pull's last part has
# landed, every part within window, so delete what the replica held when it
# began and no part named. A post is pruned only within the window: any of a
# whole one, else one created at or after its floor. A comment or tag only on a
# post the window listed, and a tag only one the owner's AI gave: a manual tag
# made on the replica is the owner's only once it takes the request, so the
# dump may not name it yet. Rows the replica holds as
# anything but approved when the prune runs, a pending post of the user's own
# or one removed while the pull ran, are not the dump's.
# The permission is checked before each deletion, so a live event that lands
# while the prune runs stops the rest of it.
def hold_prune(forum_id, named, held, pull, window):
    if not hold_permitted(forum_id, pull) or not window:
        return
    listed = dict(named["listed"])
    if held == None:
        held, earlier = hold_kept(forum_id, pull)
        listed.update(earlier)
    floor = window.get("floor")
    pruned = False
    for row in mochi.db.rows("select id, created from posts where forum=? and status='approved'", forum_id) or []:
        if row["id"] not in held["posts"] or row["id"] in named["posts"]:
            continue
        if floor != None and number(row["created"]) < floor:
            continue
        if not hold_permitted(forum_id, pull):
            return
        post_purge(forum_id, row["id"], copies=True)
        pruned = True
    counted = {}
    for row in mochi.db.rows("select id, post from comments where forum=? and status='approved'", forum_id) or []:
        if row["id"] not in held["comments"] or row["id"] in named["comments"] or row["post"] not in listed:
            continue
        if not hold_permitted(forum_id, pull):
            return
        replica_comment_drop(forum_id, row["id"])
        counted[row["post"]] = True
        pruned = True
    for row in mochi.db.rows("select t.id as id, t.object as object from tags t join posts p on p.id=t.object where p.forum=? and t.source!='manual'", forum_id) or []:
        if row["id"] not in held["tags"] or row["id"] in named["tags"] or row["object"] not in listed:
            continue
        if not hold_permitted(forum_id, pull):
            return
        mochi.db.execute("delete from tags where id=?", row["id"])
        pruned = True
    for post in counted:
        recount_post_comments(post)
    if pruned:
        mochi.db.execute("update forums set updated=? where id=?", mochi.time.now(), forum_id)

# replica_comment_drop(forum_id, id) deletes a comment the replica holds, with
# its tags, attachments and votes.
def replica_comment_drop(forum_id, id):
    mochi.db.execute("delete from tags where object=?", id)
    replica_attachments_drop(forum_id, id, "comment")
    mochi.db.execute("delete from votes where comment=?", id)
    mochi.db.execute("delete from comments where id=? and forum=?", id, forum_id)

# replica_attachments_drop(forum_id, object, kind) deletes the forum's copies of
# the attachments of object, a post ("object") or comment ("comment"), and
# nothing else: a file of the user's own, the only copy of one they posted,
# stays, as does any row another forum holds under that id.
def replica_attachments_drop(forum_id, object, kind):
    for row in mochi.db.rows("select * from attachments where object=? and kind=? and entity=?", object, attachment_kind(kind), forum_id) or []:
        mochi.db.execute("delete from attachments where id=?", row["id"])
        attachment_forget(row)

# Insert one part of the forum schema, or a whole schema, into local database
# texts(row, keys) -> whether each of keys holds a string in row: a check of
# its content would stop the handler on any other type.
def texts(row, keys):
    if type(row) != "dict":
        return False
    for key in keys:
        if type(row.get(key, "")) != "string":
            return False
    return True

# tag_pulled(label, source) -> the label a pulled tag keeps, or None. A manual
# tag was held to validate_tag when the owner took it; one the owner's AI gave
# names whatever it found, "münchen" and "c++" included, so it is held to a
# name shown to people, of a tag's length.
def tag_pulled(label, source):
    if type(label) != "string":
        return None
    if source == "manual":
        return validate_tag(label)
    label = label.strip()
    if not label or len(label) > 200 or not mochi.text.valid(label, "display"):
        return None
    return label

def schema_remote(forum_id, remote, id):
    """The record a dumped row may hold: '' for one that is not a record, or
    that another row of the forum holds already. The unique index on (forum,
    remote) would otherwise abort the whole import, and on conflict (id) does
    not cover it."""
    if not remote_ok(remote) or remote_held(forum_id, str(remote), id):
        return ""
    return str(remote)

def schema_import(forum_id, schema):
    for p in (schema.get("posts") or []):
        # The owner's copy is the post: one held here that missed an edit takes
        # its words, link, marks and counts. Only a row of this forum is
        # updated: the owner could name an id that already exists in another of
        # the user's forums, and that row must not be touched or moved here.
        # Apply the same validation the P2P submit path enforces; the dump is
        # owner-supplied and could otherwise seed the replica with an id, a
        # title or a body (a path in the id, bidi overrides, over-length) that
        # event_post_create_event rejects. Clients build addresses from the id.
        if not texts(p, ["id", "member", "name", "title", "body"]) or not mochi.text.valid(p["id"], "id"):
            continue
        # A post and a comment never share an id, and another forum's post is
        # not this forum's to write: what is hung on the id, its tags and
        # attachments, would hang on that row too.
        if identifier_foreign(p["id"], "posts", forum_id):
            continue
        if not mochi.text.valid(p["member"], "author"):
            continue
        name = name_strip(p["name"])
        if not mochi.text.valid(name, "name"):
            continue
        if not mochi.text.valid(p["title"], "name"):
            continue
        if not mochi.text.valid(p["body"], "text"):
            continue
        card = link_clean(p.get("url"), p.get("thumbnail"), p.get("embed"))
        mochi.db.execute(
            "insert into posts (id, forum, member, name, title, body, up, down, comments, created, updated, edited, remote, url, thumbnail, embed, sensitive, language, mentions) values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) on conflict (id) do update set title=excluded.title, body=excluded.body, up=excluded.up, down=excluded.down, comments=excluded.comments, edited=excluded.edited, url=excluded.url, thumbnail=excluded.thumbnail, embed=excluded.embed, sensitive=excluded.sensitive, language=excluded.language, mentions=excluded.mentions where posts.forum=excluded.forum",
            p.get("id", ""), forum_id, p.get("member", ""), name,
            p.get("title", ""), p.get("body", ""), number(p.get("up", 0)), number(p.get("down", 0)),
            number(p.get("comments", 0)), number(p.get("created", 0)), number(p.get("updated", 0)), number(p.get("edited", 0)),
            schema_remote(forum_id, p.get("remote", ""), p["id"]),
            card[0], card[1], card[2],
            1 if p.get("sensitive") in (1, True, "1") else 0, language_tag(p.get("language", "")),
            mention_stored(mention_ids(p.get("mentions")))
        )
        # The dump is approved-only, so a row we hold as pending or removed is a
        # stale status whose event never reached us; insert or ignore alone
        # would leave it that way forever.
        mochi.db.execute("update posts set status='approved' where id=? and forum=? and status!='approved'",
            p.get("id", ""), forum_id)
        attachments_land(p.get("attachments"), "posts", p["id"], forum_id)
    for c in (schema.get("comments") or []):
        if not texts(c, ["post"]):
            continue
        # Only accept a comment whose post is a post in THIS forum.
        if not mochi.db.exists("select 1 from posts where id=? and forum=?", c.get("post", ""), forum_id):
            continue
        # Same validation the P2P submit path applies. A parent is a comment
        # id or nothing; the threads a client draws hang on it.
        if not texts(c, ["id", "member", "name", "body"]) or not mochi.text.valid(c["id"], "id"):
            continue
        if identifier_foreign(c["id"], "comments", forum_id):
            continue
        parent = c.get("parent") or ""
        if parent and (type(parent) != "string" or not mochi.text.valid(parent, "id")):
            continue
        if not mochi.text.valid(c["member"], "author"):
            continue
        name = name_strip(c["name"])
        if not mochi.text.valid(name, "name"):
            continue
        if not mochi.text.valid(c["body"], "text"):
            continue
        # As with posts: the owner's words and counts, on a row of this forum.
        mochi.db.execute(
            "insert into comments (id, forum, post, parent, member, name, body, up, down, created, edited, attachment, remote, mentions) values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) on conflict (id) do update set body=excluded.body, up=excluded.up, down=excluded.down, edited=excluded.edited, mentions=excluded.mentions where comments.forum=excluded.forum",
            c.get("id", ""), forum_id, c.get("post", ""), parent,
            c.get("member", ""), name, c.get("body", ""),
            number(c.get("up", 0)), number(c.get("down", 0)), number(c.get("created", 0)), number(c.get("edited", 0)),
            comment_anchor(c.get("post", ""), forum_id, c.get("attachment", "")),
            schema_remote(forum_id, c.get("remote", ""), c["id"]),
            mention_stored(mention_ids(c.get("mentions")))
        )
        # Same staleness correction as the posts loop above.
        mochi.db.execute("update comments set status='approved' where id=? and forum=? and status!='approved'",
            c.get("id", ""), forum_id)
        attachments_land(c.get("attachments"), "comments", c["id"], forum_id)
    for t in (schema.get("tags") or []):
        if type(t) != "dict":
            continue
        # Only tag a post or comment that belongs to this forum.
        obj = t.get("object", "")
        if not mochi.db.exists("select 1 from posts where id=? and forum=?", obj, forum_id) and not mochi.db.exists("select 1 from comments where id=? and forum=?", obj, forum_id):
            continue
        # The checks event_tag_add makes of the same fields.
        if type(t.get("id")) != "string" or not mochi.text.valid(t["id"], "id"):
            continue
        source = t.get("source") or "manual"
        if type(source) != "string" or not mochi.text.valid(source, "name"):
            source = "manual"
        label = tag_pulled(t.get("label"), source)
        if not label:
            continue
        qid = t.get("qid") or ""
        if qid and (type(qid) != "string" or not mochi.text.valid(qid, "line")):
            continue
        relevance = t.get("relevance") or 0
        if type(relevance) not in ["int", "float"]:
            relevance = 0
        mochi.db.execute(
            "insert or ignore into tags (id, object, label, qid, relevance, source) values (?, ?, ?, ?, ?, ?)",
            t.get("id", ""), obj, label, qid, relevance, source
        )

# Handle view request for a forum (used for remote forum viewing)
def event_view(e):
    forum_id = e.header("to")
    requester = e.header("from")

    # Get entity info - must be a forum we own
    entity = mochi.entity.info(forum_id)
    if not entity or entity.get("class") != "forum":
        e.stream.write({"error": "errors.forum_not_found"})
        return

    # Get forum from database
    forum = get_forum(forum_id)
    if not forum:
        e.stream.write({"error": "errors.forum_not_found"})
        return

    forum_name = entity.get("name", forum.get("name", ""))
    fingerprint = entity.get("fingerprint", forum_fingerprint(forum_id))

    if not check_event_access(requester, forum_id, "view"):
        e.stream.write({"error": "errors.not_allowed_to_view_this_forum"})
        return

    can_post = check_event_access(requester, forum_id, "post")
    can_moderate = check_event_access(requester, forum_id, "moderate")

    # Moderators see every status; everyone else sees approved posts plus their
    # own pending. Removed/shadowbanned content (status='removed') never leaves
    # the owner to a non-moderator. Mirrors the local action_view filter -
    # filtering only status!='removed' still leaked pending pre-moderation posts.
    if can_moderate:
        posts = [reader_row(post, True) for post in mochi.db.rows("select * from posts where forum=? order by pinned desc, updated desc limit 100", forum_id) or []]
    else:
        posts = [reader_row(post, False) for post in mochi.db.rows("select * from posts where forum=? and " + SEEN + " order by pinned desc, updated desc limit 100", forum_id, requester) or []]

    # Each post carries the number of comments the requester may see, as the
    # local view does: a list of them was unbounded, and a busy post's would
    # not decode. The thread itself is post/view's. Same visibility rule for
    # comments: moderators all, others approved plus their own pending.
    counts = {}
    ids = [post["id"] for post in posts]
    if ids:
        marks = ",".join(["?" for _ in ids])
        if can_moderate:
            rows = mochi.db.rows("select post, count(*) as count from comments where forum=? and post in (" + marks + ") group by post", forum_id, *ids)
        else:
            rows = mochi.db.rows("select post, count(*) as count from comments where forum=? and post in (" + marks + ") and " + SEEN + " group by post", *([forum_id] + ids + [requester]))
        for row in rows or []:
            counts[row["post"]] = row["count"]
    formatted_posts = []
    for post in posts:
        post_data = dict(post)
        post_data["body_markdown"] = mochi.text.markdown(post["body"])
        post_data["attachments"] = attachment_list(post["id"], forum_id)
        post_data["comments"] = counts.get(post["id"], 0)
        post_data["tags"] = mochi.db.rows("select id, label, qid, source, relevance from tags where object=?", post["id"]) or []
        formatted_posts.append(post_data)

    # Get banner for remote viewers
    banner = forum.get("banner", "")
    banner_html = mochi.text.markdown(banner) if banner else ""

    e.stream.write(development_answer("posts", {
        "name": forum_name,
        "fingerprint": fingerprint,
        "banner": banner,
        "banner_html": banner_html,
        "posts": formatted_posts,
        "can_post": can_post,
        "can_moderate": can_moderate,
    }))

# Handle access check request from subscribers
def event_access_check(e):
    forum_id = e.header("to")
    # The requester is the authenticated sender (core sets the stream "from" to the
    # caller's identity). Do NOT trust a content-supplied user id: it would let any
    # peer probe an arbitrary user's access/restriction status. Matches event_view.
    requester = e.header("from")
    # Answered for the access levels alone, each once: the list is the
    # requester's, and anything else in it is no question this forum answers.
    asked = e.content("operations")
    operations = []
    if type(asked) in ("list", "tuple"):
        for op in asked:
            if type(op) == "string" and op in ACCESS_LEVELS and op not in operations:
                operations.append(op)

    # Get entity info - must be a forum we own
    entity = mochi.entity.info(forum_id)
    if not entity or entity.get("class") != "forum":
        e.stream.write({"error": "errors.forum_not_found"})
        return

    # The requester's access, worked out once for every level asked.
    result = event_access(requester, forum_id, operations) if operations else {}
    for op in operations:
        if result[op] and op in ["post", "comment", "vote"]:
            # Also check for restrictions (muted/banned)
            if check_restriction(forum_id, requester, op):
                result[op] = False

    e.stream.write(result)

# The author asks what became of their own submissions. Answers only for rows
# this forum holds that the caller wrote, so it cannot be used to read another
# member's pending or removed content. An id we do not hold is left out rather
# than reported, since a refused submission is already told so by post/reject.
def event_status_check(e):
    forum_id = e.header("to")
    requester = e.header("from")

    entity = mochi.entity.info(forum_id)
    if not entity or entity.get("class") != "forum":
        e.stream.write({"error": "errors.forum_not_found"})
        return

    posts = {}
    for id in (e.content("posts") or [])[:100]:
        if not mochi.text.valid(id, "id"):
            continue
        row = mochi.db.row("select status, hidden from posts where id=? and forum=? and member=?", id, forum_id, requester)
        if row:
            posts[id] = status_seen(row)

    comments = {}
    for id in (e.content("comments") or [])[:100]:
        if not mochi.text.valid(id, "id"):
            continue
        row = mochi.db.row("select status, hidden from comments where id=? and forum=? and member=?", id, forum_id, requester)
        if row:
            comments[id] = status_seen(row)

    e.stream.write({"posts": posts, "comments": comments})

# Handle post view request for remote viewing
def event_post_view(e):
    forum_id = e.header("to")
    requester = e.header("from")
    post_id = e.content("post")

    if not post_id:
        e.stream.write({"error": "errors.post_id_required"})
        return

    # Get entity info - must be a forum we own
    entity = mochi.entity.info(forum_id)
    if not entity or entity.get("class") != "forum":
        e.stream.write({"error": "errors.forum_not_found"})
        return

    # Get forum from database
    forum = get_forum(forum_id)
    if not forum:
        e.stream.write({"error": "errors.forum_not_found"})
        return


    if not check_event_access(requester, forum_id, "view"):
        e.stream.write({"error": "errors.not_allowed_to_view_this_forum"})
        return

    # Get post
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum_id)
    if not post:
        e.stream.write({"error": "errors.post_not_found"})
        return

    can_vote = check_event_access(requester, forum_id, "vote")
    can_comment = check_event_access(requester, forum_id, "comment")
    can_moderate = check_event_access(requester, forum_id, "moderate")

    # Moderators see any status; the author sees their own PENDING post only,
    # which a post their shadowban hid stays to them (status_seen): removed is
    # hidden even from the author, and a shadowbanned author cannot tell.
    if not can_moderate:
        visible = post["status"] == "approved" or (post["member"] == requester and status_seen(post) == "pending")
        if not visible:
            e.stream.write({"error": "errors.post_not_found"})
            return
    post = reader_row(post, can_moderate)

    post_data = dict(post)
    post_data["body_markdown"] = mochi.text.markdown(post["body"])
    post_data["attachments"] = attachment_list(post_id, forum_id)
    post_data["tags"] = mochi.db.rows("select id, label, qid, source, relevance from tags where object=?", post_id) or []

    # Get requester's vote on the post
    post_vote = mochi.db.row("select vote from votes where post=? and comment='' and voter=?", post_id, requester)
    post_data["user_vote"] = post_vote["vote"] if post_vote else ""

    # One part of the thread: its comments flat, each with the requester's
    # vote, for the requester to gather and assemble into the tree. A test's
    # owner answers whole, as one before parts (development "answers/whole").
    part = None if development("answers/whole", False) else e.content("part")
    if part != None:
        if not part_cursor(part, THREAD_SPECS):
            e.stream.write({"error": "errors.invalid_data"})
            return
        if can_moderate:
            lists, next = part_take(THREAD_SPECS, ["comments"], {"comments": [forum_id, post_id]}, part, part_budget())
        else:
            lists, next = part_take(THREAD_VISIBLE, ["comments"], {"comments": [forum_id, post_id, requester]}, part, part_budget())
        lists["comments"] = [reader_row(c, can_moderate) for c in lists["comments"]]
        comments = lists["comments"]
        ids = [c["id"] for c in comments]
        votes = {}
        if ids:
            for v in mochi.db.rows("select comment, vote from votes where post=? and voter=? and comment in (" + ",".join(["?" for _ in ids]) + ")", *([post_id, requester] + ids)) or []:
                votes[v["comment"]] = v["vote"]
        for c in comments:
            c["user_vote"] = votes.get(c["id"], "")
        reply = {
            "forum": strip_forum_config(forum, False),
            "post": post_data,
            "comments": comments,
            "member": None,
            "can_vote": can_vote,
            "can_comment": can_comment,
            "can_moderate": can_moderate,
            "part": part,
        }
        if next:
            reply["next"] = next
        e.stream.write(development_answer("view", reply))
        return

    # Fetch every visible comment for the post in one query, then assemble the
    # tree in memory, batching the requester's votes, so the thread costs a
    # fixed handful of queries instead of one per comment.
    if can_moderate:
        all_comments = mochi.db.rows("select * from comments where forum=? and post=? order by created desc",
            forum_id, post_id) or []
    else:
        all_comments = mochi.db.rows("select * from comments where forum=? and post=? and " + SEEN + " order by created desc",
            forum_id, post_id, requester) or []
    all_comments = [reader_row(c, can_moderate) for c in all_comments]

    comment_votes = {}
    for v in mochi.db.rows("select comment, vote from votes where post=? and comment!='' and voter=?", post_id, requester) or []:
        comment_votes[v["comment"]] = v["vote"]

    children = {}
    for c in all_comments:
        children.setdefault(c["parent"], []).append(c)

    def get_comments(parent_id, depth):
        if depth > 100:
            return []
        out = []
        for c in children.get(parent_id, []):
            c["children"] = get_comments(c["id"], depth + 1)
            c["can_vote"] = can_vote
            c["can_comment"] = can_comment
            c["user_vote"] = comment_votes.get(c["id"], "")
            out.append(c)
        return out

    comments = get_comments("", 0)

    e.stream.write(development_answer("view", {
        "forum": strip_forum_config(forum, False),
        "post": post_data,
        "comments": comments,
        "member": None,
        "can_vote": can_vote,
        "can_comment": can_comment,
        "can_moderate": can_moderate,
    }))

# MODERATION EVENT HANDLERS (for delegated moderators)

# Handle moderation queue request from delegated moderators
def event_moderation_queue(e):
    forum_id = e.header("to")
    requester = e.header("from")

    forum = get_forum(forum_id)
    if not forum:
        e.stream.write({"error": "errors.forum_not_found"})
        return

    if not check_event_access(requester, forum_id, "moderate"):
        e.stream.write({"error": "errors.not_allowed_to_moderate"})
        return

    # One part of the queue, its lists gathered and counted by the requester.
    part = e.content("part")
    if part != None:
        if not part_cursor(part, QUEUE_SPECS):
            e.stream.write({"error": "errors.invalid_data"})
            return
        budget = part_budget()
        lists, next = part_take(QUEUE_SPECS, QUEUE_ORDER, {"posts": [forum_id], "comments": [forum_id], "reports": [forum_id]}, part, budget)
        for name in ["posts", "comments"]:
            rows = lists[name]
            lists[name] = part_attach(rows, forum_id, budget, "comment" if name == "comments" else "object", name == "comments")
            if len(lists[name]) < len(rows):
                next = {"list": name, "after": [lists[name][-1]["id"]]}
                if name == "posts":
                    lists["comments"] = []
                lists["reports"] = []
                break
        reply = {"forum": strip_forum_config(forum, False), "part": part}
        reply.update(lists)
        if next:
            reply["next"] = next
        e.stream.write(development_answer("queue", reply))
        return

    e.stream.write(moderation_queue_data(forum))

# Handle moderation reports request from delegated moderators
def event_moderation_reports(e):
    forum_id = e.header("to")
    requester = e.header("from")
    status = e.content("status") or "pending"

    forum = get_forum(forum_id)
    if not forum:
        e.stream.write({"error": "errors.forum_not_found"})
        return

    if not check_event_access(requester, forum_id, "moderate"):
        e.stream.write({"error": "errors.not_allowed_to_moderate"})
        return

    if status not in ["pending", "resolved", "all"]:
        e.stream.write({"error": "errors.invalid_status"})
        return

    e.stream.write(moderation_reports_data(forum, status))

# Handle moderation log request from delegated moderators
def event_moderation_log(e):
    forum_id = e.header("to")
    requester = e.header("from")
    limit_str = e.content("limit")

    forum = get_forum(forum_id)
    if not forum:
        e.stream.write({"error": "errors.forum_not_found"})
        return

    if not check_event_access(requester, forum_id, "moderate"):
        e.stream.write({"error": "errors.not_allowed_to_moderate"})
        return

    limit = 50
    if limit_str and mochi.text.valid(str(limit_str), "natural"):
        limit = min(int(limit_str), 200)

    cursor = log_cursor(e.content("before"))
    if cursor == False:
        e.stream.write({"error": "errors.invalid_data"})
        return

    e.stream.write(moderation_log_data(forum, limit, cursor))

# A member on another server searching the forum's members, for a mention or
# a restriction: their copy holds no roster, so the owner answers, to a
# requester who may view the forum, as action_member_search answers here.
def event_members_search(e):
    forum_id = e.header("to")
    requester = e.header("from")
    if not get_forum(forum_id) or not owned(forum_id):
        e.stream.write({"error": "errors.forum_not_found"})
        return
    if not check_event_access(requester, forum_id, "view"):
        e.stream.write({"error": "errors.not_allowed_to_view_this_forum"})
        return
    # The roster is told only to a member or a moderator, as its callers are:
    # the mention picker of a member's copy, and moderation. On a public forum
    # anyone who may view it becomes a member by subscribing
    # (event_subscribe_event), so any subscriber may search the roster; what
    # this refuses is a viewer who has not subscribed.
    if not mochi.db.exists("select 1 from members where forum=? and id=?", forum_id, requester) and not check_event_access(requester, forum_id, "moderate"):
        e.stream.write({"error": "errors.not_allowed"})
        return
    query = e.content("query")
    if type(query) != "string" or len(query) > 100:
        query = ""
    e.stream.write({"members": members_found(forum_id, query.lower().strip())})

# Handle restrictions list request from delegated moderators
def event_restrictions(e):
    forum_id = e.header("to")
    requester = e.header("from")

    forum = get_forum(forum_id)
    if not forum:
        e.stream.write({"error": "errors.forum_not_found"})
        return

    if not check_event_access(requester, forum_id, "moderate"):
        e.stream.write({"error": "errors.not_allowed_to_moderate"})
        return

    # One part of the restrictions, gathered and ordered by the requester.
    part = e.content("part")
    if part != None:
        if not part_cursor(part, RESTRICTION_SPECS):
            e.stream.write({"error": "errors.invalid_data"})
            return
        lists, next = part_take(RESTRICTION_SPECS, ["restrictions"], {"restrictions": [forum_id]}, part, part_budget())
        reply = {"restrictions": restrictions_named(forum_id, lists["restrictions"]), "part": part}
        if next:
            reply["next"] = next
        e.stream.write(reply)
        return

    e.stream.write(moderation_restrictions_data(forum))

# Handle report resolution request from delegated moderators
def event_report_resolve_action(e):
    forum_id = e.header("to")
    requester = e.header("from")
    report_id = e.content("report")
    action = e.content("action")

    forum = get_forum(forum_id)
    if not forum:
        e.stream.write({"error": "errors.forum_not_found"})
        return

    if not check_event_access(requester, forum_id, "moderate"):
        e.stream.write({"error": "errors.not_allowed_to_moderate"})
        return

    if not report_id:
        e.stream.write({"error": "errors.report_id_required"})
        return

    report = mochi.db.row("select * from reports where id=? and forum=?", report_id, forum_id)
    if not report:
        e.stream.write({"error": "errors.report_not_found"})
        return

    if report.get("status") != "pending":
        e.stream.write({"error": "errors.report_already_resolved"})
        return

    if action not in ["removed", "ignored"]:
        e.stream.write({"error": "errors.invalid_action"})
        return

    report_settle(forum, report, requester, action)
    e.stream.write({"success": True})

# CROSS-APP PROXY ACTIONS

# Proxy user search to people app
def action_users_search(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    query = a.input("search", "")
    results = mochi.service.call("people", "users/search", query)
    return {"data": {"results": results}}

# Proxy groups list to people app
def action_groups(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    groups = mochi.service.call("friends", "groups/list")
    return {"data": {"groups": groups}}

# RSS

# Escape special XML characters
def escape_xml(s):
    if not s:
        return ""
    s = s.replace("&", "&amp;")
    s = s.replace("<", "&lt;")
    s = s.replace(">", "&gt;")
    s = s.replace('"', "&quot;")
    return s

# Get or create an RSS token for an entity+mode combination
def action_rss_token(a):
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return

    entity = a.input("entity")
    mode = a.input("mode")
    if not entity or not mode:
        a.error.label(400, "errors.missing_entity_or_mode")
        return
    if mode != "posts" and mode != "all":
        a.error.label(400, "errors.invalid_mode")
        return

    if entity == "*":
        forum_id = "*"
    else:
        forum = get_forum(entity)
        if not forum:
            a.error.label(404, "errors.forum_not_found")
            return
        forum_id = forum["id"]

    # Check existing token
    existing = mochi.db.row("select token from rss where entity=? and mode=?", forum_id, mode)
    if existing:
        return {"data": {"token": existing["token"]}}

    # Create new token, bound to the feed action and this forum alone. A feed
    # URL is shared casually and lives in reader histories and proxy logs, so
    # it must not also authorise the app's other actions.
    if forum_id == "*":
        token = mochi.token.create("rss", ["rss"], 0, "rss", "")
    else:
        # Bound to the fingerprint, not the id: a subscriber's server holds no
        # entity row for a forum it did not create, so the only identifier it
        # can compare is the one in the URL - which is the fingerprint the feed
        # URL is built from. Core accepts either identifier for an entity it
        # does host, so an owner's existing token keeps working.
        token = mochi.token.create("rss", ["rss"], 0, ":forum/rss", forum["fingerprint"] if forum.get("fingerprint") else forum_fingerprint(forum_id))
    if not token:
        a.error.label(500, "errors.failed_to_create_token")
        return

    now = mochi.time.now()
    mochi.db.execute("insert into rss (token, entity, mode, created) values (?, ?, ?, ?)", token, forum_id, mode, now)
    return {"data": {"token": token}}

# Revoke a forum's RSS access: delete the core token(s) and rss row(s) so the RSS
# URL stops working. The next Copy RSS URL mints a fresh token.
def action_rss_token_revoke(a):
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return

    entity = a.input("entity")
    if not entity:
        a.error.label(400, "errors.missing_entity_or_mode")
        return

    if entity == "*":
        forum_id = "*"
    else:
        forum = get_forum(entity)
        if not forum:
            a.error.label(404, "errors.forum_not_found")
            return
        forum_id = forum["id"]

    rss_tokens_revoke(forum_id)
    return {"data": {"ok": True}}

# Serve RSS feed for all subscribed forums
def action_rss_all(a):
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return

    user_id = a.user.identity.id

    # Look up mode from token
    token = a.input("token")
    mode = "posts"
    if token:
        rss_row = mochi.db.row("select mode from rss where token=? and entity='*'", token)
        if rss_row:
            mode = rss_row["mode"]

    # RSS requires absolute links (scheme + host), built where forums answers
    # on the host the feed was fetched from.
    base = a.origin + a.base
    a.header("Content-Type", "application/rss+xml; charset=utf-8")
    a.print('<?xml version="1.0" encoding="UTF-8"?>\n')
    a.print('<rss version="2.0">\n')
    a.print('<channel>\n')
    a.print('<title>' + escape_xml(mochi.app.label("rss.all_forums_title")) + '</title>\n')
    a.print('<link>' + escape_xml(base) + '</link>\n')
    a.print('<description>' + escape_xml(mochi.app.label("rss.all_forums_description")) + '</description>\n')

    # Build forum name lookup
    forum_names = {}
    all_forums = mochi.db.rows("select id, name from forums")
    for f in all_forums:
        forum_names[f["id"]] = f["name"]

    if mode == "all":
        rows = mochi.db.rows("""
            select 'post' as type, p.id, p.forum, p.name as author, p.title, p.body, p.created
            from posts p inner join members m on p.forum = m.forum
            where m.id = ? and p.status = 'approved'
            union all
            select 'comment' as type, c.id, c.forum, c.name as author, '' as title, c.body, c.created
            from comments c inner join members m on c.forum = m.forum inner join posts p on p.id = c.post and p.forum = c.forum
            where m.id = ? and c.status = 'approved' and p.status = 'approved'
            order by created desc limit 100
        """, user_id, user_id)
    else:
        rows = mochi.db.rows("""
            select 'post' as type, p.id, p.forum, p.name as author, p.title, p.body, p.created
            from posts p inner join members m on p.forum = m.forum
            where m.id = ? and p.status = 'approved'
            order by p.created desc limit 50
        """, user_id)

    if rows:
        a.print('<lastBuildDate>' + mochi.time.local(rows[0]["created"], "rfc822") + '</lastBuildDate>\n')

    # Build post title lookup for comment "Re: title" format
    post_titles = {}
    comment_posts = {}
    if mode == "all":
        comment_ids = [row["id"] for row in rows if row["type"] == "comment"]
        if comment_ids:
            for cid in comment_ids:
                comment_row = mochi.db.row("select post from comments where id=?", cid)
                if comment_row:
                    comment_posts[cid] = comment_row["post"]
                    post_row = mochi.db.row("select title from posts where id=?", comment_row["post"])
                    if post_row:
                        post_titles[cid] = post_row["title"]

    for row in rows:
        item_id = row["id"]
        forum_id = row["forum"]
        forum_fp = forum_fingerprint(forum_id) if mochi.text.valid(forum_id, "entity") else forum_id
        forum_name = forum_names.get(forum_id, mochi.app.label("moderation.forum_unknown"))
        body = row["body"]
        cut = text_cut_plain(body, 500)
        if cut != body:
            body = cut + "..."

        if row["type"] == "comment":
            parent_title = post_titles.get(item_id, "")
            if parent_title:
                title = forum_name + ": " + mochi.app.label("rss.comment_reply", title=parent_title)
            else:
                title = forum_name + ": " + mochi.app.label("rss.comment_by", author=row["author"])
        else:
            title = forum_name + ": " + row["title"] if row["title"] else forum_name

        if row["type"] == "comment":
            link = base + "/" + forum_fp + "/" + comment_posts.get(item_id, item_id)
        else:
            link = base + "/" + forum_fp + "/" + item_id

        a.print('<item>\n')
        a.print('<title>' + escape_xml(title) + '</title>\n')
        a.print('<link>' + escape_xml(link) + '</link>\n')
        a.print('<description>' + escape_xml(body) + '</description>\n')
        a.print('<pubDate>' + mochi.time.local(row["created"], "rfc822") + '</pubDate>\n')
        a.print('<guid isPermaLink="false">' + escape_xml(item_id) + '</guid>\n')
        if row["type"] == "post":
            item_tags = mochi.db.rows("select label from tags where object=?", item_id) or []
            for it in item_tags:
                a.print('<category>' + escape_xml(it["label"]) + '</category>\n')
        a.print('</item>\n')

    a.print('</channel>\n')
    a.print('</rss>\n')

# Serve RSS feed for a forum entity
def action_rss(a):
    if not a.user:
        a.error.label(401, "errors.authentication_required")
        return

    forum_id = a.input("forum")
    if not forum_id:
        a.error.label(400, "errors.no_forum_specified")
        return

    forum = get_forum(forum_id)
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return

    forum_id = forum["id"]

    # A token authorises ONE forum, so a row matching this entity is the
    # authorisation. Checked before the access gate: a query token authenticates
    # as its ISSUER, which would pass the gate for any forum the issuer owns.
    token = a.input("token")
    mode = "posts"
    rss_row = None
    if token:
        rss_row = mochi.db.row("select mode from rss where token=? and entity=?", token, forum_id)
        if not rss_row:
            a.error.label(403, "errors.not_allowed_to_view_this_forum")
            return
        mode = rss_row["mode"]

    # can_view_forum, not check_access: a member of a REMOTE forum holds no
    # local ACL row, so check_access alone refuses the feed to the subscribers
    # it exists for.
    if not rss_row and not can_view_forum(a, forum_id, a.user.identity.id if a.user else None):
        a.error.label(403, "errors.not_allowed_to_view_this_forum")
        return

    forum_name = forum.get("name", mochi.app.label("moderation.forum_unknown"))
    fingerprint = forum_fingerprint(forum_id)
    # RSS requires absolute links (scheme + host); readers can't resolve relative
    # ones. Built where forums answers on the host the feed was fetched from.
    base = a.origin + a.base

    a.header("Content-Type", "application/rss+xml; charset=utf-8")
    a.print('<?xml version="1.0" encoding="UTF-8"?>\n')
    a.print('<rss version="2.0">\n')
    a.print('<channel>\n')
    a.print('<title>' + escape_xml(forum_name) + '</title>\n')
    a.print('<link>' + escape_xml(base + "/" + fingerprint) + '</link>\n')
    a.print('<description>' + escape_xml(mochi.app.label("rss.feed_description", name=forum_name)) + '</description>\n')

    if mode == "all":
        # Interleave posts and comments by date, only approved content
        rows = mochi.db.rows("""
            select 'post' as type, id, name as author, title, body, created from posts where forum=? and status='approved'
            union all
            select 'comment' as type, c.id, c.name as author, '' as title, c.body, c.created from comments c join posts p on p.id=c.post and p.forum=c.forum where c.forum=? and c.status='approved' and p.status='approved'
            order by created desc limit 100
        """, forum_id, forum_id)
    else:
        rows = mochi.db.rows("select 'post' as type, id, name as author, title, body, created from posts where forum=? and status='approved' order by created desc limit 50", forum_id)

    if rows:
        a.print('<lastBuildDate>' + mochi.time.local(rows[0]["created"], "rfc822") + '</lastBuildDate>\n')

    # Build post title + parent-post lookup for comments (Re: title, and the link
    # target - a comment lives on its post's page).
    post_titles = {}
    comment_posts = {}
    if mode == "all":
        comment_ids = [row["id"] for row in rows if row["type"] == "comment"]
        if comment_ids:
            for cid in comment_ids:
                comment_row = mochi.db.row("select post from comments where id=?", cid)
                if comment_row:
                    comment_posts[cid] = comment_row["post"]
                    post_row = mochi.db.row("select title from posts where id=?", comment_row["post"])
                    if post_row:
                        post_titles[cid] = post_row["title"]

    for row in rows:
        item_id = row["id"]
        body = row["body"]
        cut = text_cut_plain(body, 500)
        if cut != body:
            body = cut + "..."

        if row["type"] == "comment":
            parent_title = post_titles.get(item_id, "")
            if parent_title:
                title = mochi.app.label("rss.comment_reply", title=parent_title)
            else:
                title = mochi.app.label("rss.comment_by", author=row["author"])
            link = base + "/" + fingerprint + "/" + comment_posts.get(item_id, item_id)
        else:
            title = row["title"] if row["title"] else forum_name
            link = base + "/" + fingerprint + "/" + item_id

        a.print('<item>\n')
        a.print('<title>' + escape_xml(title) + '</title>\n')
        a.print('<link>' + escape_xml(link) + '</link>\n')
        a.print('<description>' + escape_xml(body) + '</description>\n')
        a.print('<pubDate>' + mochi.time.local(row["created"], "rfc822") + '</pubDate>\n')
        a.print('<guid isPermaLink="false">' + escape_xml(item_id) + '</guid>\n')
        if row["type"] == "post":
            item_tags = mochi.db.rows("select label from tags where object=?", item_id) or []
            for it in item_tags:
                a.print('<category>' + escape_xml(it["label"]) + '</category>\n')
        a.print('</item>\n')

    a.print('</channel>\n')
    a.print('</rss>')

# Update user interests based on a vote on a post
def update_interests_from_vote(post_id, positive):
    tags = mochi.db.rows("select qid from tags where object=? and source='ai' and qid != ''", post_id)
    if not tags:
        return
    qids = [t["qid"] for t in tags]
    delta = 5 if positive else -10
    mochi.interests.adjust(qids, delta)

# Update user interests based on a manually added tag
def update_interests_from_manual_tag(label):
    results = mochi.qid.search(label, "en")
    if results and len(results) > 0:
        top = results[0]
        if top["label"].lower() == label.lower():
            mochi.interests.adjust(top["qid"], 10)

# Adjust interest weight for a specific tag QID
def action_tag_interest(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    qid = a.input("qid")
    direction = a.input("direction")
    if not qid:
        a.error.label(400, "errors.qid_required")
        return
    if direction == "up":
        mochi.interests.adjust(qid, 15)
    elif direction == "down":
        mochi.interests.adjust(qid, -20)
    elif direction == "remove":
        mochi.interests.remove(qid)
    else:
        a.error.label(400, "errors.invalid_direction")
        return
    return {"data": {"ok": True}}


# Score posts by relevance to user interests
# Resolve the qid labels score_posts_relevant left on each post and drop its
# internal scoring fields, in one batch lookup. Both the single-forum and the
# All-forums list run it after scoring.
def resolve_match_labels(posts):
    all_match_qids = []
    for p in posts:
        if "_matches" in p:
            for m in p["_matches"]:
                if m["qid"] not in all_match_qids:
                    all_match_qids.append(m["qid"])
    match_labels = mochi.qid.lookup(all_match_qids, "en") if all_match_qids else {}
    for p in posts:
        if "_matches" in p:
            matches = p.pop("_matches")
            for m in matches:
                m["label"] = match_labels.get(m["qid"], m["qid"]) if type(match_labels) == type({}) else m["qid"]
            p["matches"] = matches
        if "_score" in p:
            p.pop("_score")


def score_posts_relevant(posts, forum_data, sort="ai"):
    interests = mochi.interests.top(30)
    if not interests:
        return posts, []

    # Build interest map: qid -> weight
    interest_map = {}
    for i in interests:
        interest_map[i["qid"]] = i["weight"]

    # Build negative interest map for penalties
    negative_interests = mochi.interests.bottom(30)
    negative_map = {}
    for i in negative_interests:
        negative_map[i["qid"]] = i["weight"]

    # Get all post IDs
    post_ids = [p["id"] for p in posts]
    if not post_ids:
        return posts, []

    # Batch-load AI tags for all posts
    placeholders = ", ".join(["?" for _ in post_ids])
    all_tags = mochi.db.rows(
        "select object, qid, relevance from tags where object in (" + placeholders + ") and source='ai' and qid != ''",
        *post_ids
    ) or []
    post_tags = {}
    for t in all_tags:
        pid = t["object"]
        if pid not in post_tags:
            post_tags[pid] = []
        post_tags[pid].append(t)

    # Score each post
    now_ts = mochi.time.now()
    scored = []
    for p in posts:
        pid = p["id"]
        tags = post_tags.get(pid, [])
        best_score = 0
        matches = []
        for t in tags:
            qid = t["qid"]
            relevance = t["relevance"] if t["relevance"] else 0.5
            weight = interest_map.get(qid, 0)
            if weight > 0:
                tag_score = weight * relevance
                if tag_score > best_score:
                    best_score = tag_score
                matches.append({"qid": qid, "score": tag_score})

        # Penalty from negative interests
        worst_penalty = 0
        for t in tags:
            qid = t["qid"]
            relevance = t["relevance"] if t["relevance"] else 0.5
            neg_weight = negative_map.get(qid, 0)
            if neg_weight < 0:
                penalty = neg_weight * relevance / 100
                if penalty < worst_penalty:
                    worst_penalty = penalty

        # Time decay: halve score every 7 days
        age_hours = max((now_ts - p["created"]) / 3600, 1)
        decay = 168.0 / (age_hours + 168.0)
        score = best_score * decay
        if worst_penalty < 0:
            score = score * max(0, 1 + worst_penalty)

        # Sort matches by score descending
        matches = sorted(matches, key=lambda m: -m["score"])
        p["_score"] = score
        p["_matches"] = matches[:3]
        scored.append(p)

    # Sort by score descending, then created descending
    scored = sorted(scored, key=lambda p: (-p["_score"], -p["created"]))

    # AI re-ranking for sort=ai (or legacy sort=relevant) when forum has an AI account
    if sort in ("ai", "relevant"):
        scored = ai_rerank(forum_data, scored, interests)

    return scored, interests

# AI re-ranking: re-score top candidates using LLM, with the forum's AI
# account, or the user's default for All forums (forum_data {}).
def ai_rerank(forum_data, posts, interests):
    if not posts:
        return posts
    account = resolve_ai_account(forum_data.get("ai_account", 0))
    if not account:
        return posts

    # Only re-rank top 50 candidates
    candidates = posts[:50]
    rest = posts[50:]

    # Check cache freshness — skip if all candidates have fresh scores (< 1 hour).
    # A score is kept against the post's own forum, so All forums, which
    # ranks the posts of many, reads and writes each where one forum's view
    # does.
    now_ts = mochi.time.now()
    cache_cutoff = now_ts - 3600
    cached = {}
    all_fresh = True
    placeholders = ", ".join(["?" for _ in candidates])
    cache_rows = mochi.db.rows(
        "select forum, post, score, computed from score_cache where post in (" + placeholders + ")",
        *[p["id"] for p in candidates]
    ) or []
    forums = {p["id"]: p["forum"] for p in candidates}
    for row in cache_rows:
        if row["computed"] > cache_cutoff and forums.get(row["post"]) == row["forum"]:
            cached[row["post"]] = row["score"]
    if len(cached) < len(candidates):
        all_fresh = False

    if all_fresh and len(cached) == len(candidates):
        # Use cached scores
        for p in candidates:
            p["_score"] = cached.get(p["id"], 0)
        candidates = sorted(candidates, key=lambda p: (-p["_score"], -p["created"]))
        return candidates + rest

    # Build interest summary
    summary = mochi.interests.summary()
    if not summary:
        interest_labels = []
        for i in interests:
            interest_labels.append(i["qid"])
        summary = ", ".join(interest_labels[:15])

    # Build post summaries for the prompt
    post_lines = []
    for i, p in enumerate(candidates):
        title = p.get("title", "")
        body = p.get("body", "")
        body = text_cut_plain(body, 200)
        text = (title + ": " + body).strip() if title else body
        tags = [m["qid"] for m in p.get("_matches", [])]
        tag_str = ", ".join(tags) if tags else "none"
        post_lines.append(str(i) + ". [" + tag_str + "] " + text.replace("\n", " "))

    # The forum's own prompt where every candidate is of one forum, as one
    # forum's view is; the default across forums.
    held = {p["forum"]: True for p in candidates}
    prompt = get_ai_prompt(list(held)[0], "score") if len(held) == 1 else AI_PROMPT_SCORE
    prompt = prompt.replace("{{interests}}", summary).replace("{{posts}}", "\n".join(post_lines))

    result = mochi.ai.prompt(prompt, account=account)
    if result["status"] != 200:
        return candidates + rest

    # Parse scores
    text = result["text"].strip()
    if text.startswith("```"):
        lines = text.split("\n")
        text = "\n".join(lines[1:-1])
    scores = json.decode(text, None)
    if not scores:
        return candidates + rest

    # Apply scores and update cache
    score_map = {}
    for s in scores:
        idx = s.get("index", -1)
        sc = s.get("score", 0)
        if type(idx) == "int" and idx >= 0 and idx < len(candidates):
            score_map[idx] = sc

    for i, p in enumerate(candidates):
        ai_score = score_map.get(i, 0)
        p["_score"] = ai_score
        mochi.db.execute("insert or replace into score_cache (forum, post, score, computed) values (?, ?, ?, ?)",
            p["forum"], p["id"], ai_score, now_ts)

    candidates = sorted(candidates, key=lambda p: (-p["_score"], -p["created"]))
    return candidates + rest


# Internal: subscribe `user` to forum `forum_id`. Idempotent.
# Returns {"fingerprint": fp, "subscribed": bool} or {"error": key, "code": N}.
def _subscribe_to_forum(user, forum_id, server):
    user_id = user.identity.id

    if not mochi.text.valid(forum_id, "entity"):
        return {"error": "errors.invalid_id", "code": 400}

    # Our own forum: there is nothing to subscribe to.
    if user_id and owned(forum_id):
        return {"fingerprint": forum_fingerprint(forum_id) or "", "subscribed": True}

    if mochi.db.exists("select id from members where forum=? and id=?", forum_id, user_id):
        fp = forum_fingerprint(forum_id) or ""
        return {"fingerprint": fp, "subscribed": True}

    schema = None
    peer = None
    forum_name = ""
    if server:
        peer = mochi.remote.peer(server)
        if not peer:
            return {"error": "errors.unable_to_connect_to_server", "code": 502}
        response = mochi.remote.request(forum_id, "forums", "information", {"forum": forum_id}, peer)
        if response.get("error"):
            if response.get("transport"):
                return {"error": "errors.remote", "code": remote_status(response, 502)}
            return {"error": response["error"], "code": remote_status(response, 404)}
        forum_name = response.get("name", "")
    else:
        directory = mochi.directory.get(forum_id)
        if not directory:
            return {"error": "errors.forum_not_found_in_directory", "code": 404}
        forum_name = directory["name"]
        server = directory.get("location", "")
        if server:
            peer = mochi.remote.peer(server)

    now = mochi.time.now()
    fp = forum_fingerprint(forum_id) or ""
    # populated=0 until a pull completes; the forum is held, and the schema
    # asked for as a subscriber, as in forum_subscribe.
    mochi.db.execute("""replace into forums ( id, name, members, updated, server, fingerprint, populated ) values ( ?, ?, ?, ?, ?, ?, 0 )""",
        forum_id, forum_name, 0, now, server or "", fp)

    mochi.db.execute("insert into members ( forum, id, name, subscribed ) values ( ?, ?, ?, ? ) on conflict ( forum, id ) do update set name=excluded.name, subscribed=excluded.subscribed", forum_id, user_id, user.identity.name, now)

    if peer:
        schema = schema_fetch(forum_id, peer, SCHEMA_START, user.identity.name)
    pulling = schema and not schema.get("error")
    if pulling:
        mochi.db.execute("update forums set synced=? where id=?", mochi.time.now(), forum_id)

    # Subscribe before the schema is applied, so a pull that stops short still
    # leaves a subscription, and the owner's answer to it pulls the schema again
    # when this one never arrived.
    mochi.message.send(
        {"from": user_id, "to": forum_id, "service": "forums", "event": "subscribe"},
        {"name": user.identity.name},
        []
    )
    mochi.broadcast.touch(forum_id)

    # The first part only, as in forum_subscribe: the calling app's request
    # gives up after 30 seconds, and a person who then sends again posts twice.
    if pulling and insert_forum_schema(forum_id, schema, peer, budget=0):
        schema_completed(forum_id)

    return {"fingerprint": fp, "subscribed": False}


# Internal: post on `forum_id` as `user`, subscriber-side path. Returns
# {"forum", "post", "fingerprint"} or {"error", "code"}. `post_id` is
# caller-minted so a retried or duplicated delivery forwards the same id and the
# owner's insert or ignore dedups it.
def _post_to_forum_subscriber(user, forum_id, post_id, title, body, tags=None):
    user_id = user.identity.id
    user_name = user.identity.name

    if not mochi.text.valid(post_id, "id"):
        return {"error": "errors.invalid_post_id", "code": 400}
    # A retry names the user's own post in this forum again; an id any other
    # post or comment holds is not the caller's to take, and the replace
    # below would move or overwrite that row.
    own = mochi.db.exists("select 1 from posts where id=? and forum=? and member=?", post_id, forum_id, user_id)
    if not own and identifier_held(post_id):
        return {"error": "errors.invalid_post_id", "code": 400}
    if not mochi.text.valid(title, "name"):
        return {"error": "errors.invalid_title", "code": 400}
    if not mochi.text.valid(body, "text"):
        return {"error": "errors.invalid_body", "code": 400}

    forum = get_forum(forum_id)
    if not forum:
        return {"error": "errors.forum_not_found", "code": 404}

    # Our own forum: land the post here, as action_post_create does for the
    # owner. A submit to ourselves would meet the pending copy written below
    # and answer with its status, so the post would never leave pending.
    if user_id and owned(forum_id):
        if not check_event_access(user_id, forum_id, "post"):
            return {"error": "errors.not_allowed_to_post", "code": 403}
        restriction = check_restriction(forum_id, user_id, "post")
        if restriction:
            return {"error": "errors.restriction_" + restriction, "code": 403}
        moderator = check_event_access(user_id, forum_id, "moderate")
        if not moderator and check_rate_limit(forum, user_id, "post"):
            return {"error": "errors.rate_limit_post", "code": 429}
        status = status_initial(forum, user_id, "post", moderator)
        post_land(forum, user_id, user_name, post_id, title, body, status, tags, user_id)
        follow(forum_id, post_id)
        return {"forum": forum_id, "post": post_id, "fingerprint": forum_fingerprint(forum_id) or ""}

    access_response = mochi.remote.request(forum_id, "forums", "access/check", {
        "operations": ["post"],
        "user": user_id,
    })
    if not access_response.get("post", False):
        return {"error": access_response.get("error", "errors.not_allowed_to_post"), "code": 403}

    now = mochi.time.now()

    # Normalise tags through the same validator the owner uses so we don't
    # forward invalid strings that the owner would just drop. Stays empty
    # for normal posts that don't supply any.
    validated_tags = []
    for t in (tags or []):
        v = validate_tag(t)
        if v:
            validated_tags.append(v)

    content = {"id": post_id, "title": title, "body": body}
    if validated_tags:
        content["tags"] = validated_tags

    mochi.message.send(
        {"from": user_id, "to": forum_id, "service": "forums", "event": "post/submit"},
        content
    )

    # Save locally for optimistic UI (status pending until owner confirms).
    # `replace into` keeps re-entry on N-firing replicas idempotent — the
    # second call rewrites the same row with the same values.
    mochi.db.execute("replace into posts ( id, forum, member, name, title, body, status, created, updated ) values ( ?, ?, ?, ?, ?, ?, 'pending', ?, ? )",
        post_id, forum_id, user_id, user_name, title, body, now, now)
    follow(forum_id, post_id)

    fp = forum_fingerprint(forum_id) or ""
    return {"forum": forum_id, "post": post_id, "fingerprint": fp}


# Internal: read-only check that `user` could post to `forum_id` -
# _subscribe_to_forum's resolution without writes. An unreachable owner fails
# the check, unlike subscribe. Returns {"fingerprint", "subscribed"} or
# {"error", "code"}.
def _check_forum(user, forum_id):
    user_id = user.identity.id

    if not mochi.text.valid(forum_id, "entity"):
        return {"error": "errors.invalid_id", "code": 400}

    # Our own forum: the answer is local, the same gates action_post_create
    # applies to the owner.
    if user_id and owned(forum_id):
        if not check_event_access(user_id, forum_id, "post"):
            return {"error": "errors.not_allowed_to_post", "code": 403}
        restriction = check_restriction(forum_id, user_id, "post")
        if restriction:
            return {"error": "errors.restriction_" + restriction, "code": 403}
        return {"fingerprint": forum_fingerprint(forum_id) or "", "subscribed": True}

    subscribed = mochi.db.exists("select id from members where forum=? and id=?", forum_id, user_id)

    # An unsubscribed caller must resolve the forum publicly; a subscriber
    # already knows it (and may have joined a private forum the directory
    # does not list), so the directory gate applies only before membership.
    if not subscribed and not mochi.directory.get(forum_id):
        return {"error": "errors.forum_not_found_in_directory", "code": 404}

    # Probe the owner even when subscribed: membership proves neither present
    # reachability nor that the member can still post — access may have been
    # revoked, or the member muted, since subscribing.
    access_response = mochi.remote.request(forum_id, "forums", "access/check", {
        "operations": ["post"],
        "user": user_id,
    })
    if not access_response.get("post", False):
        return {"error": access_response.get("error", "errors.not_allowed_to_post"), "code": remote_status(access_response, 403)}

    fp = forum_fingerprint(forum_id) or ""
    return {"fingerprint": fp, "subscribed": subscribed}


# Whether an app/* service event came from the user it acts for. The app.json
# `apps` allowlist is no gate: it checks `from-app`, an unsigned wire field the
# sender writes about itself. The sender identity is signed and the callers
# (help.star) are self-directed, so sender must equal recipient.
def _app_event_is_self(e):
    sender = e.header("from")
    return bool(sender) and e.user and e.user.identity and sender == e.user.identity.id


# Service event: another local app asks whether the user could subscribe and
# post to a forum, without changing anything - the read-only counterpart of
# event_app_subscribe.
def event_app_check(e):
    if not _app_event_is_self(e):
        e.write({"error": "errors.access_denied", "code": 403})
        return
    forum_id = e.content("forum") or ""
    result = _check_forum(e.user, forum_id)
    if "error" in result:
        e.write({"error": result["error"], "code": result["code"]})
        return
    e.write({
        "fingerprint": result.get("fingerprint", ""),
        "subscribed": result.get("subscribed", False),
    })


# Service event: another local app asks us to subscribe the user to a forum.
# Caller restriction is declared in app.json events block.
def event_app_subscribe(e):
    if not _app_event_is_self(e):
        e.write({"error": "errors.access_denied", "code": 403})
        return
    forum_id = e.content("forum") or ""
    result = _subscribe_to_forum(e.user, forum_id, "")
    if "error" in result:
        e.write({"error": result["error"], "code": result["code"]})
        return
    e.write({
        "fingerprint": result.get("fingerprint", ""),
        "subscribed": result.get("subscribed", False),
    })


# Service event: another local app asks us to post as the user. Subscribes first
# (idempotent), then posts via the subscriber-side path. The caller supplies
# `id` so a duplicated delivery forwards one id and the owner dedups it.
def event_app_post(e):
    if not _app_event_is_self(e):
        e.write({"error": "errors.access_denied", "code": 403})
        return
    post_id = e.content("id") or ""
    forum_id = e.content("forum") or ""
    title = e.content("title") or ""
    body = e.content("body") or ""
    tags = e.content("tags") or []

    sub_result = _subscribe_to_forum(e.user, forum_id, "")
    if "error" in sub_result:
        e.write({"error": sub_result["error"], "code": sub_result["code"]})
        return

    post_result = _post_to_forum_subscriber(e.user, forum_id, post_id, title, body, tags)
    if "error" in post_result:
        e.write({"error": post_result["error"], "code": post_result["code"]})
        return

    e.write({
        "forum": post_result["forum"],
        "post": post_result["post"],
        "fingerprint": post_result["fingerprint"],
    })

# === Links, outside authors and communities on other networks (the federation plan, phase 14) ===
#
# Three things a forum did not have. A post may carry a link, with what a
# card shows of it - thumbnail, title, description - read from the page where
# the app holds the url grant for its host, and carried to every subscriber
# with the post. An author may be a person on another network, stored as their
# own permanent identifier and never disguised as a Mochi identity; their
# avatar is wherever their network keeps it. And a community on another
# network, read and written through one of the user's linked Lemmy accounts,
# is a forums row keyed by the community's address, with a fingerprint derived
# from it for routing; its posts and comments arrive from the account's server
# with their authors as that network names them, and the user's posts,
# comments and votes go back through the account.

# What a post keeps of a link.
LINK_MAXIMUM = 2048
EMBED_MAXIMUM = 500

# Seconds between polls of the subscribed communities' newest posts.
COMMUNITY_INTERVAL = 300

# How many of the newest posts a poll reads, and how many comments a thread
# refresh reads.
COMMUNITY_PAGE = 50
COMMUNITY_COMMENTS = 300

# Seconds a step of a settings import spends before booking the next.
IMPORT_BUDGET = 40

# The characters core derives a fingerprint from, so a community's derived
# fingerprint is shaped as an entity's is.
FINGERPRINT_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz"

def forum_fingerprint(forum_id):
    """A forum's fingerprint: the entity's, or for a community on another
    network nine characters derived from its address as core derives an
    entity's from its id."""
    if mochi.text.valid(forum_id, "entity"):
        return mochi.entity.fingerprint(forum_id)
    digest = mochi.crypto.hash.sha256(forum_id)
    return "".join([FINGERPRINT_ALPHABET[int(digest[2 * i:2 * i + 2], 16) % len(FINGERPRINT_ALPHABET)] for i in range(9)])

def community_schema_create():
    """The columns this phase adds, at creation and by the migration alike."""
    def add(table, column, ddl):
        if not any([c["name"] == column for c in mochi.db.table(table)]):
            mochi.db.execute("alter table " + table + " add column " + column + " " + ddl)
    add("forums", "account", "text not null default ''")
    add("forums", "community", "text not null default ''")
    add("posts", "url", "text not null default ''")
    add("posts", "thumbnail", "text not null default ''")
    add("posts", "embed", "text not null default ''")
    add("posts", "remote", "text not null default ''")
    add("comments", "remote", "text not null default ''")

# === Links ===

def safe_web_link(value):
    """A link kept only as a web one, within the length a post carries."""
    link = str(value or "").strip()
    if len(link) > LINK_MAXIMUM or " " in link:
        return ""
    return link if link.startswith("https://") or link.startswith("http://") else ""

def post_link_input(a):
    """The link a form names: None when the form does not name one, "" to
    clear it, the link itself, or False when it is not a web link. An empty
    field reads as None through a.input, so its presence is read from the
    field's values: an edit that clears the link sends the field empty."""
    link = a.input("url")
    if link == None:
        return "" if len(a.inputs("url")) > 0 else None
    link = link.strip()
    if not link:
        return ""
    return safe_web_link(link) or False

def link_host(link):
    host = link.split("//", 1)[1].split("/", 1)[0] if "//" in link else ""
    host = host.split("@")[-1]
    return host.split(":", 1)[0].lower()

def embed_encode(fields):
    """The card's words as the post keeps them: title, description, site and
    page, each cut, and the link's media type where its network gave one, as
    JSON; empty where there are none."""
    clean = {}
    for key in ("title", "description", "site", "page", "type"):
        value = text_cut_plain(str(fields.get(key, "") or "").strip(), EMBED_MAXIMUM) if type(fields) == "dict" else ""
        if key == "page":
            value = safe_web_link(value)
        if key == "type" and (len(value) > 100 or value.count("/") != 1 or " " in value):
            value = ""
        if value:
            clean[key] = value
    return json.encode(clean) if clean else ""

def link_card(link):
    """(url, thumbnail, embed) for a link: what its page shows, read where the
    app holds the url grant for the page's host, else the bare link."""
    if not link:
        return ("", "", "")
    host = link_host(link)
    if not host or not mochi.permission.check("url:" + host):
        return (link, "", "")
    card = mochi.url.card(link)
    if not card:
        return (link, "", "")
    return (link, safe_web_link(card.get("image", "")), embed_encode(card))

def link_content(e):
    """(url, thumbnail, embed) from an event, checked as link_clean does."""
    return link_clean(e.content("url"), e.content("thumbnail"), e.content("embed"))

def link_clean(url, thumbnail, embed):
    """(url, thumbnail, embed) from a peer, each checked: the links web ones,
    the embed a JSON object of short strings or nothing."""
    url = safe_web_link(url)
    if not url:
        return ("", "", "")
    if type(embed) == "string":
        embed = json.decode(embed, None)
    return (url, safe_web_link(thumbnail), embed_encode(embed) if type(embed) == "dict" else "")

def link_fields(data, card):
    """The link and its card on an event or a request, where there is one;
    None leaves the event silent about the link, as an edit that did not
    touch it is."""
    if card == None:
        return data
    data["url"] = card[0]
    data["thumbnail"] = card[1]
    data["embed"] = card[2]
    return data

def post_link_apply(post_id, link):
    """Apply a form's link to a post: None leaves it, "" clears it, a link is
    read for its card. Answers the card stored, or None when nothing moved."""
    if link == None:
        return None
    card = link_card(link)
    mochi.db.execute("update posts set url=?, thumbnail=?, embed=? where id=?", card[0], card[1], card[2], post_id)
    return card

# === Communities ===

def is_community(forum):
    """Whether a forums row is a community on another network, read and
    written through one of the user's linked accounts."""
    return bool(forum and forum.get("account"))

def lemmy_account(id):
    acc = mochi.account.get(id) if id else None
    return acc if acc and acc.get("type") == "lemmy" and not acc.get("hosted") else None

def community_account(forum):
    return lemmy_account(forum.get("account", "")) if forum else None

def community_through(forum, acc):
    """Whether a community's row is read through the linked account acc: a
    server's listing speaks for the communities its account reads, not for one
    read through another account, joined as a hosted account or hosted here."""
    return forum.get("account") == acc["id"] and not is_joined(forum) and not forum.get("hosted")

def community_posting(forum):
    """Whether the user may write to a community: its account is linked and
    on, or the hosted account it was joined with is still theirs."""
    if is_joined(forum):
        acc = joined_account(forum)
    else:
        acc = community_account(forum)
    return bool(acc and acc.get("enabled", 1))

def community_handle(name, host):
    """A community's handle, name@host, as its network writes it after the
    sign that marks a community; '' where the name or the host is missing."""
    name, host = str(name or "").strip(), str(host or "").strip().lower()
    if not name or not host or "@" in name or " " in name or "/" in name:
        return ""
    return name + "@" + host

def address_handle(address):
    """The handle a community's address carries where it has the form Lemmy,
    PieFed and Mbin give one, https://host/c/name or https://host/m/name; ''
    for any other."""
    rest = str(address or "").split("://", 1)
    parts = rest[1].split("/") if len(rest) == 2 else []
    if len(parts) != 3 or parts[1] not in ("c", "m"):
        return ""
    return community_handle(parts[2], parts[0])

def community_destination(forum):
    """Where a post or comment written in a community goes: the community as
    its network writes one, !name@host (its address where its handle is not
    known), and the identifier of the account it goes out as. None for a
    forum that is not a community, or whose account is gone."""
    if not is_community(forum):
        return None
    acc = joined_account(forum) if is_joined(forum) else community_account(forum)
    if not acc or not acc.get("identifier"):
        return None
    handle = forum.get("handle", "")
    return {"community": "!" + handle if handle else (forum.get("address") or forum["id"]), "account": acc["identifier"]}

def destination_set(a, forum):
    """Names on a community's row where what is written in it goes, for a
    signed-in caller only: an anonymous one runs as the owner, whose accounts
    are theirs alone."""
    if a.user and is_community(forum):
        found = community_destination(forum)
        if found:
            forum["destination"] = found
    return forum

def lemmy_answer(answer):
    """The data of an answer the server accepted, else None."""
    if not answer:
        return None
    status = answer.get("status", 0)
    if type(status) not in ("int", "float") or status < 200 or status > 299:
        return None
    data = answer.get("data")
    return data if type(data) == "dict" else None

def lemmy_get(acc, path, query=None):
    return lemmy_answer(mochi.account.request(acc["id"], "GET", path, query=query or {}))

def lemmy_send(acc, path, body):
    return lemmy_answer(mochi.account.request(acc["id"], "POST", path, body=body))

def lemmy_number(value):
    return int(value) if type(value) in ("int", "float") else 0

def community_row(acc, community, user_id, user_name):
    """The forums row for a community on the account's server, made or
    refreshed: keyed by the community's address, named by its title, its
    description the banner, the server's own id kept for the account's calls,
    and the user its one member. Answers the row, or None for no address."""
    address = safe_web_link(community.get("actor_id", ""))
    if not address:
        return None
    name = text_cut_plain(str(community.get("title") or community.get("name") or address).strip(), 200)
    number = str(lemmy_number(community.get("id"))) if lemmy_number(community.get("id")) else ""
    description = text_cut_plain(str(community.get("description", "") or ""), 5000)
    handle = community_handle(community.get("name"), host_of(address)) or address_handle(address)
    now = mochi.time.now()
    held = mochi.db.row("select * from forums where id=?", address)
    if held and (is_joined(held) or held.get("hosted")):
        # Joined as a hosted account, or hosted here: no linked account's
        # listing takes it over.
        return None
    if held:
        mochi.db.execute("update forums set name=?, account=?, community=?, banner=?, handle=? where id=?", name, acc["id"], number, description, handle, address)
    else:
        mochi.db.execute("insert into forums ( id, name, members, updated, fingerprint, account, community, banner, handle ) values ( ?, ?, 1, ?, ?, ?, ?, ?, ? )",
            address, name, now, forum_fingerprint(address), acc["id"], number, description, handle)
    if user_id:
        mochi.db.execute("insert into members ( forum, id, name, subscribed ) values ( ?, ?, ?, ? ) on conflict ( forum, id ) do update set name=excluded.name, subscribed=excluded.subscribed",
            address, user_id, user_name or "", now)
    return mochi.db.row("select * from forums where id=?", address)

def community_author(acc, user_id, creator):
    """The author a creator view names: the user where it is their own
    account, else the person's own identifier; and their display name."""
    actor = safe_web_link(creator.get("actor_id", "")) if type(creator) == "dict" else ""
    if user_id and actor and actor == str(acc.get("url", "") or ""):
        member = user_id
    else:
        member = actor
    name = text_cut_plain(str(creator.get("display_name") or creator.get("name") or "").strip(), 200) if type(creator) == "dict" else ""
    return (member, name or member)

def community_vote_store(forum, post_id, comment_id, user_id, my_vote):
    """The user's own vote on a view, as the server reports it."""
    if not user_id or type(my_vote) not in ("int", "float"):
        return
    if int(my_vote) == 0:
        mochi.db.execute("delete from votes where post=? and comment=? and voter=?", post_id, comment_id, user_id)
    else:
        mochi.db.execute("replace into votes ( forum, post, comment, voter, vote ) values ( ?, ?, ?, ?, ? )",
            forum["id"], post_id, comment_id, user_id, "up" if int(my_vote) > 0 else "down")

def community_post_store(forum, acc, view, user_id, id=None):
    """A post view as a row of the community's forum, new or refreshed by the
    post's id on the server; a row's author stays as first stored, so the
    user's own posts keep their identity. A new row takes id where given (the
    user's own post, kept under the id its create was asked for with), else
    a new one. Answers the row's id, or None."""
    post = view.get("post") if type(view) == "dict" else None
    if type(post) != "dict" or not lemmy_number(post.get("id")):
        return None
    remote = "post/" + str(lemmy_number(post.get("id")))
    existing = mochi.db.row("select id from posts where forum=? and remote=?", forum["id"], remote)
    if post.get("deleted") or post.get("removed"):
        if existing:
            post_purge(forum["id"], existing["id"])
        return None
    counts = view.get("counts") if type(view.get("counts")) == "dict" else {}
    title = text_cut_plain(str(post.get("name", "") or "").strip(), 1000) or "-"
    body = str(post.get("body", "") or "")
    url = safe_web_link(post.get("url"))
    thumbnail = safe_web_link(post.get("thumbnail_url"))
    embed = embed_encode({"title": post.get("embed_title"), "description": post.get("embed_description"), "page": post.get("ap_id"), "type": post.get("url_content_type")})
    created = mochi.time.parse(str(post.get("published", "") or "")) or mochi.time.now()
    updated = mochi.time.parse(str(post.get("updated", "") or "")) or created
    up, down, comments = lemmy_number(counts.get("upvotes")), lemmy_number(counts.get("downvotes")), lemmy_number(counts.get("comments"))
    locked = 1 if post.get("locked") else 0
    pinned = 1 if post.get("featured_community") else 0
    if existing:
        post_id = existing["id"]
        mochi.db.execute("update posts set title=?, body=?, url=?, thumbnail=?, embed=?, up=?, down=?, comments=?, updated=?, locked=?, pinned=?, status='approved' where id=?",
            title, body, url, thumbnail, embed, up, down, comments, updated, locked, pinned, post_id)
        mochi.db.commit.fire("posts", "update", post_id)
    else:
        member, name = community_author(acc, user_id, view.get("creator"))
        if not mochi.text.valid(member, "author"):
            return None
        candidate = id or mochi.uid()
        # Or ignored: a create sent again while the first was still with the
        # server took that one's answer (core shares a keyed create under way),
        # and stores the same post under the same id as the first does; a
        # poll of the community may have stored it meanwhile under its own.
        # The post is whichever row holds it now.
        mochi.db.execute("insert or ignore into posts ( id, forum, member, name, title, body, url, thumbnail, embed, remote, up, down, comments, created, updated, locked, pinned ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
            candidate, forum["id"], member, name, title, body, url, thumbnail, embed, remote, up, down, comments, created, updated, locked, pinned)
        stored = mochi.db.row("select id from posts where forum=? and remote=?", forum["id"], remote)
        if not stored:
            return None
        post_id = stored["id"]
        if post_id == candidate:
            mochi.db.commit.fire("posts", "insert", post_id)
            if created > (forum.get("updated") or 0):
                mochi.db.execute("update forums set updated=? where id=?", created, forum["id"])
    community_vote_store(forum, post_id, "", user_id, view.get("my_vote"))
    return post_id

def community_comment_store(forum, acc, post, view, user_id, gone=None, id=None):
    """A comment view as a row of the post, new or refreshed by its id on the
    server. Its parent is the comment before it on the path the server
    gives, so parents are stored first. A comment the server shows deleted or
    removed goes with its replies, as a comment deleted in a forum here does;
    gone, the server's ids of those a listing shows so, keeps a reply under
    one from coming back. A new row takes id where given, as in
    community_post_store. Answers the row's id, or None."""
    comment = view.get("comment") if type(view) == "dict" else None
    if type(comment) != "dict" or not lemmy_number(comment.get("id")):
        return None
    remote = "comment/" + str(lemmy_number(comment.get("id")))
    existing = mochi.db.row("select id, post from comments where forum=? and remote=?", forum["id"], remote)
    above = str(comment.get("path", "") or "").split(".")[1:-1]
    if comment.get("deleted") or comment.get("removed") or any([number in (gone or {}) for number in above]):
        if existing:
            comment_purge(forum["id"], existing)
        return None
    counts = view.get("counts") if type(view.get("counts")) == "dict" else {}
    body = str(comment.get("content", "") or "")
    created = mochi.time.parse(str(comment.get("published", "") or "")) or mochi.time.now()
    edited = mochi.time.parse(str(comment.get("updated", "") or "")) or 0
    up, down = lemmy_number(counts.get("upvotes")), lemmy_number(counts.get("downvotes"))
    if existing:
        comment_id = existing["id"]
        mochi.db.execute("update comments set body=?, up=?, down=?, edited=?, status='approved' where id=?", body, up, down, edited, comment_id)
    else:
        parent = ""
        path = str(comment.get("path", "") or "").split(".")
        if len(path) >= 3:
            above = mochi.db.row("select id from comments where forum=? and remote=?", forum["id"], "comment/" + path[-2])
            parent = above["id"] if above else ""
        member, name = community_author(acc, user_id, view.get("creator"))
        if not mochi.text.valid(member, "author"):
            return None
        candidate = id or mochi.uid()
        # Or ignored, as in community_post_store: the comment is whichever row
        # holds it now.
        mochi.db.execute("insert or ignore into comments ( id, forum, post, parent, member, name, body, up, down, created, edited, remote ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
            candidate, forum["id"], post["id"], parent, member, name, body, up, down, created, edited, remote)
        stored = mochi.db.row("select id from comments where forum=? and remote=?", forum["id"], remote)
        if not stored:
            return None
        comment_id = stored["id"]
        if comment_id == candidate:
            mochi.db.commit.fire("comments", "insert", comment_id)
    community_vote_store(forum, post["id"], comment_id, user_id, view.get("my_vote"))
    return comment_id

def community_comments_refresh(forum, post, user_id):
    """The thread of a community's post as its server shows it now; a joined
    community's arrives as the group announces it."""
    if is_joined(forum):
        return
    acc = community_account(forum)
    remote = str(post.get("remote", "") or "")
    if not acc or not remote.startswith("post/"):
        return
    data = lemmy_get(acc, "comment/list", {"post_id": remote[5:], "max_depth": "8", "limit": str(COMMUNITY_COMMENTS), "sort": "New", "type_": "All"})
    if data == None:
        return
    views = [v for v in (data.get("comments") or []) if type(v) == "dict" and type(v.get("comment")) == "dict"]
    gone = {str(lemmy_number(v["comment"].get("id"))): True for v in views if v["comment"].get("deleted") or v["comment"].get("removed")}
    # Parents before children: a path lists a comment's ancestors, so the
    # shorter it is the nearer the root.
    for view in sorted(views, key=lambda v: len(str(v["comment"].get("path", "") or ""))):
        community_comment_store(forum, acc, post, view, user_id, gone)
    recount_post_comments(post["id"])

def community_poll(acc, user_id, user_name=""):
    """The newest posts of the account's subscribed communities, as its
    server's timeline lists them, into their forums; a community not held yet
    becomes one. Answers how many posts are new."""
    page = mochi.account.timeline(acc["id"], limit=COMMUNITY_PAGE)
    count = 0
    for view in (page or {}).get("items") or []:
        if type(view) != "dict" or type(view.get("community")) != "dict":
            continue
        address = safe_web_link(view["community"].get("actor_id", ""))
        forum = mochi.db.row("select * from forums where id=?", address) if address else None
        if not forum:
            forum = community_row(acc, view["community"], user_id, user_name)
            if not forum:
                continue
        elif not community_through(forum, acc):
            continue
        before = mochi.db.exists("select 1 from posts where forum=? and remote=?", forum["id"], "post/" + str(lemmy_number((view.get("post") or {}).get("id"))))
        if community_post_store(forum, acc, view, user_id) and not before:
            count += 1
    return count

def community_accounts():
    """The linked accounts any community is read through."""
    ids = {}
    for row in mochi.db.rows("select distinct account from forums where account!=''") or []:
        ids[row["account"]] = True
    return [acc for acc in [lemmy_account(id) for id in ids] if acc]

def ensure_communities_poll():
    """Keep the recurring poll scheduled while any community is held."""
    if not community_accounts():
        return
    for se in mochi.schedule.list():
        if se.event == "schedule_communities_poll":
            return
    mochi.schedule.every("schedule_communities_poll", {}, COMMUNITY_INTERVAL)

def schedule_communities_poll(e):
    if e.source != "schedule":
        return
    accounts = community_accounts()
    if not accounts:
        for se in mochi.schedule.list():
            if se.event == "schedule_communities_poll":
                se.cancel()
        return
    user_id = e.user.identity.id if e.user else None
    for acc in accounts:
        if acc.get("enabled", 1):
            community_poll(acc, user_id)

def action_communities_add(a):
    """Read a linked Lemmy account's subscribed communities into forums, and
    their newest posts."""
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    acc = lemmy_account(a.input("account", ""))
    if not acc:
        a.error.label(404, "errors.account_not_linked")
        return
    user_id, user_name = a.user.identity.id, a.user.identity.name
    added, total = 0, 0
    for page in range(1, 21):
        data = lemmy_get(acc, "community/list", {"type_": "Subscribed", "limit": "50", "page": str(page)})
        if data == None:
            if page == 1:
                a.error.label(502, "errors.community_unavailable")
                return
            break
        views = [v for v in (data.get("communities") or []) if type(v) == "dict" and type(v.get("community")) == "dict"]
        for view in views:
            address = safe_web_link(view["community"].get("actor_id", ""))
            held = mochi.db.exists("select 1 from forums where id=?", address) if address else True
            if community_row(acc, view["community"], user_id, user_name):
                total += 1
                if not held:
                    added += 1
        if len(views) < 50:
            break
    posts = community_poll(acc, user_id, user_name)
    ensure_communities_poll()
    a.json({"added": added, "communities": total, "posts": posts})

def community_post_create(forum, user_id, user_name, title, body, link, sensitive, language, save, id):
    """A post into a community through the account, kept here under id. The
    first image becomes the post's link where it has none, and the other
    images go into the body as markdown, each uploaded to the server's image
    store (decision 24); a file that does not go refuses the post
    (community_uploads). The server is asked under id as the key, so a post
    asked for again once the first has its answer is answered with that
    answer, not made twice (mochi.account.object.create). Answers (result,
    None) or (None, failure)."""
    if is_joined(forum):
        return joined_post_create(forum, user_id, user_name, title, body, link, sensitive, language, save, id)
    acc = community_account(forum)
    if not acc or not acc.get("enabled", 1):
        return None, (403, "errors.account_not_linked")
    images, failure = community_uploads(acc, save)
    if failure:
        return None, failure
    body, url = community_images(body, link, images)
    object = {"kind": "post", "name": title, "community_id": lemmy_number(int(forum["community"]) if forum["community"] else 0)}
    if url:
        object["url"] = url
    if body.strip():
        object["body"] = body
    result = mochi.account.object.create(acc["id"], object, key=id)
    view = result.get("data") if result and type(result.get("data")) == "dict" else None
    if not view:
        return None, (502, "errors.community_unavailable")
    post_id = community_post_store(forum, acc, view, user_id, id)
    if not post_id:
        return None, (502, "errors.community_unavailable")
    mochi.db.execute("update posts set member=?, name=? where id=?", user_id, user_name, post_id)
    follow(forum["id"], post_id)
    return {"id": post_id, "forum": forum["id"]}, None

def community_remote(row, kind):
    """The server's id for a row - post/<n> or comment/<n> - or None."""
    remote = str(row.get("remote", "") or "")
    return remote if remote.startswith(kind + "/") and mochi.text.valid(remote[len(kind) + 1:], "natural") else None

# The community_* writers below act as the user named, through their account,
# and answer (result, None) or (None, failure).

def community_post_edit(forum, post, user_id, title, body, link, sensitive, language, save):
    """The user's edit of their own post in a community, through their
    account. Images the edit adds are uploaded as a new post's are, the first
    becoming the link where the post has none (community_images)."""
    if is_joined(forum):
        return joined_post_edit(forum, post, user_id, title, body, link, sensitive, language, save)
    acc = community_account(forum)
    remote = community_remote(post, "post")
    if not acc or not remote or post["member"] != user_id:
        return None, (403, "errors.not_allowed_to_edit_this_post")
    body, link, failure = community_edit_images(acc, post, body, link, save)
    if failure:
        return None, failure
    object = {"name": title, "body": body}
    if link != None:
        object["url"] = link
    result = mochi.account.object.update(acc["id"], remote, object)
    view = result.get("data") if result and type(result.get("data")) == "dict" else None
    if not view:
        return None, (502, "errors.community_unavailable")
    community_post_store(forum, acc, view, user_id)
    return {"forum": forum["id"], "post": post["id"]}, None

def community_post_delete(forum, post, user_id):
    if is_joined(forum):
        return joined_post_delete(forum, post, user_id)
    acc = community_account(forum)
    remote = community_remote(post, "post")
    if not acc or not remote or post["member"] != user_id:
        return None, (403, "errors.not_allowed_to_delete_this_post")
    mochi.account.object.delete(acc["id"], remote)
    post_purge(forum["id"], post["id"], user_id)
    return {"forum": forum["id"]}, None

def community_comment_create(forum, post_id, parent_id, user_id, user_name, body, save, id):
    """A comment in a community through the account, kept here under id and
    asked of the server under it as the key, as community_post_create does."""
    if is_joined(forum):
        return joined_comment_create(forum, post_id, parent_id, user_id, user_name, body, save, id)
    acc = community_account(forum)
    if not acc or not acc.get("enabled", 1):
        return None, (403, "errors.account_not_linked")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    remote = community_remote(post, "post") if post else None
    if not post or not remote:
        return None, (404, "errors.post_not_found")
    if post.get("locked"):
        return None, (403, "errors.this_post_is_locked")
    object = {"kind": "comment", "content": body, "post_id": int(remote[5:])}
    if parent_id:
        parent = mochi.db.row("select * from comments where id=? and post=?", parent_id, post_id)
        above = community_remote(parent, "comment") if parent else None
        if not above:
            return None, (404, "errors.parent_comment_not_found")
        object["parent_id"] = int(above[8:])
    images, failure = community_uploads(acc, save)
    if failure:
        return None, failure
    if images:
        object["content"] = (body or "") + "\n\n" + "\n\n".join(["![" + alt.replace("]", "") + "](" + u + ")" for u, alt in images])
    result = mochi.account.object.create(acc["id"], object, key=id)
    view = result.get("data") if result and type(result.get("data")) == "dict" else None
    if not view:
        return None, (502, "errors.community_unavailable")
    comment_id = community_comment_store(forum, acc, post, view, user_id, id=id)
    if not comment_id:
        return None, (502, "errors.community_unavailable")
    mochi.db.execute("update comments set member=?, name=? where id=?", user_id, user_name, comment_id)
    recount_post_comments(post_id)
    follow(forum["id"], post_id)
    return {"id": comment_id, "forum": forum["id"], "post": post_id}, None

def community_comment_edit(forum, comment, user_id, body):
    if is_joined(forum):
        return joined_comment_edit(forum, comment, user_id, body)
    acc = community_account(forum)
    remote = community_remote(comment, "comment")
    if not acc or not remote or comment["member"] != user_id:
        return None, (403, "errors.not_allowed_to_edit_this_comment")
    result = mochi.account.object.update(acc["id"], remote, {"content": body})
    view = result.get("data") if result and type(result.get("data")) == "dict" else None
    post = mochi.db.row("select * from posts where id=? and forum=?", comment["post"], forum["id"])
    if not view or not post:
        return None, (502, "errors.community_unavailable")
    community_comment_store(forum, acc, post, view, user_id)
    return {"forum": forum["id"], "post": comment["post"], "comment": comment["id"]}, None

def community_comment_delete(forum, comment, user_id):
    if is_joined(forum):
        return joined_comment_delete(forum, comment, user_id)
    acc = community_account(forum)
    remote = community_remote(comment, "comment")
    if not acc or not remote or comment["member"] != user_id:
        return None, (403, "errors.not_allowed_to_delete_this_comment")
    mochi.account.object.delete(acc["id"], remote)
    comment_purge(forum["id"], comment, user_id)
    return {"forum": forum["id"], "post": comment["post"]}, None

def community_vote(forum, post, comment, user_id, vote):
    """A vote on a post or a comment through the account; the server answers
    the counts, which the row takes."""
    if is_joined(forum):
        return joined_vote(forum, post, comment, user_id, vote)
    acc = community_account(forum)
    if not acc or not acc.get("enabled", 1):
        return None, (403, "errors.not_allowed_to_vote")
    score = 1 if vote == "up" else (-1 if vote == "down" else 0)
    if comment:
        remote = community_remote(comment, "comment")
        if not remote:
            return None, (404, "errors.comment_not_found")
        data = lemmy_send(acc, "comment/like", {"comment_id": int(remote[8:]), "score": score})
        view = data.get("comment_view") if data else None
        if type(view) != "dict":
            return None, (502, "errors.community_unavailable")
        community_comment_store(forum, acc, post, view, user_id)
        community_vote_store(forum, post["id"], comment["id"], user_id, score)
        return {"forum": forum["id"], "post": post["id"], "comment": comment["id"]}, None
    remote = community_remote(post, "post")
    if not remote:
        return None, (404, "errors.post_not_found")
    data = lemmy_send(acc, "post/like", {"post_id": int(remote[5:]), "score": score})
    view = data.get("post_view") if data else None
    if type(view) != "dict":
        return None, (502, "errors.community_unavailable")
    community_post_store(forum, acc, view, user_id)
    community_vote_store(forum, post["id"], "", user_id, score)
    if vote:
        update_interests_from_vote(post["id"], vote == "up")
    return {"forum": forum["id"], "post": post["id"]}, None

def community_unsubscribe(forum):
    """Leave a community: the account unfollows it on its server, and its
    rows go."""
    if is_joined(forum):
        return joined_leave(forum)
    acc = community_account(forum)
    if acc and forum.get("community"):
        lemmy_send(acc, "community/follow", {"community_id": int(forum["community"]), "follow": False})
    # The saved posts first, while the posts they name are there to find them by.
    mochi.db.execute("delete from saved where post in (select id from posts where forum=?)", forum["id"])
    forum_drop(forum["id"])
    return {}, None

# === Importing an account's settings ===

def community_name(address):
    """A community's name@host from its address, which its server resolves."""
    host = link_host(address)
    name = address.rstrip("/").rsplit("/", 1)[-1]
    return (name + "@" + host) if host and name else ""

def action_communities_import(a):
    """Import a linked Lemmy account's settings export: its followed
    communities as forums, its blocked instances as the user's domain blocks,
    and its saved posts into Saved. A long export continues in scheduled
    steps; the answer says what this step brought and whether more follow."""
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    acc = lemmy_account(a.input("account", ""))
    if not acc:
        a.error.label(404, "errors.account_not_linked")
        return
    # Lemmy 1.0 moved the export from the 0.19 interface to its own, and
    # splits the blocked instances by what is blocked of them.
    data = lemmy_get(acc, "user/export_settings") or lemmy_get(acc, "v4/account/settings/export")
    if data == None:
        a.error.label(502, "errors.community_unavailable")
        return
    links = lambda key: [safe_web_link(x) for x in (data.get(key) or []) if type(x) == "string" and safe_web_link(x)]
    blocks = []
    for key in ("blocked_instances", "blocked_instances_communities", "blocked_instances_persons"):
        for x in data.get(key) or []:
            domain = str(x).strip().lower() if type(x) == "string" else ""
            if domain and domain not in blocks:
                blocks.append(domain)
    state = {
        "account": acc["id"],
        "communities": links("followed_communities"),
        "blocks": blocks,
        "saved": links("saved_posts"),
        "done": {"communities": 0, "blocks": 0, "saved": 0},
    }
    more = import_settings_step(state, a.user.identity.id, a.user.identity.name)
    a.json({"communities": state["done"]["communities"], "blocks": state["done"]["blocks"], "saved": state["done"]["saved"], "more": more})

def import_settings_step(state, user_id, user_name):
    """A step of a settings import, under a time budget; the rest is booked
    for the next step. Answers whether more follows."""
    acc = lemmy_account(state.get("account", ""))
    if not acc:
        return False
    deadline = mochi.time.now() + IMPORT_BUDGET
    done = state["done"]
    while state["communities"] and mochi.time.now() < deadline:
        address = state["communities"].pop(0)
        if mochi.db.exists("select 1 from forums where id=?", address):
            continue
        name = community_name(address)
        found = lemmy_get(acc, "community", {"name": name}) if name else None
        view = found.get("community_view") if found else None
        if type(view) == "dict" and type(view.get("community")) == "dict":
            if community_row(acc, view["community"], user_id, user_name):
                done["communities"] += 1
    while state["blocks"] and mochi.time.now() < deadline:
        domain = state["blocks"].pop(0)
        mochi.account.block.add(domain)
        done["blocks"] += 1
    while state["saved"] and mochi.time.now() < deadline:
        address = state["saved"].pop(0)
        found = lemmy_get(acc, "resolve_object", {"q": address})
        view = found.get("post") if found else None
        if type(view) != "dict" or type(view.get("community")) != "dict":
            continue
        community_address = safe_web_link(view["community"].get("actor_id", ""))
        forum = mochi.db.row("select * from forums where id=?", community_address) if community_address else None
        if not forum:
            forum = community_row(acc, view["community"], user_id, user_name)
        if not forum or not community_through(forum, acc):
            continue
        post_id = community_post_store(forum, acc, view, user_id)
        if post_id and user_id and not mochi.db.exists("select 1 from saved where user=? and post=?", user_id, post_id):
            row = mochi.db.row("select * from posts where id=?", post_id)
            snapshot = {"id": post_id, "forum": forum["id"], "fingerprint": forum.get("fingerprint", ""), "forumName": forum["name"], "member": row["member"], "name": row["name"], "title": row["title"], "body": row["body"], "created": row["created"], "up": row["up"], "down": row["down"]}
            mochi.db.execute("insert or ignore into saved ( id, user, post, data, created ) values ( ?, ?, ?, ?, ? )", mochi.uid(), user_id, post_id, json.encode(snapshot), mochi.time.now())
            done["saved"] += 1
    ensure_communities_poll()
    if state["communities"] or state["blocks"] or state["saved"]:
        mochi.schedule.after("schedule_communities_import", state, 2)
        return True
    return False

def schedule_communities_import(e):
    if e.source != "schedule":
        return
    state = dict(e.data)
    for key in ("communities", "blocks", "saved"):
        state[key] = list(state.get(key) or [])
    state["done"] = dict(state.get("done") or {"communities": 0, "blocks": 0, "saved": 0})
    import_settings_step(state, e.user.identity.id if e.user else None, "")

# === The forum as a community on the fediverse (the federation plan, phase 20) ===
#
# A public forum is published as a community: a group account core hosts on a
# community name the owner reserves, whose followers are the forum's remote
# subscribers. Each member publishes what they write from their own server as
# their own hosted account, addressed to the community (decision 28): a post
# is a Page, a comment a Note in reply, a vote a Like or Dislike, an edit an
# Update, a deletion a Delete, and a moderator's act a Lock, Delete, Add,
# Remove or Block. The group's inbox takes these, matches each to the P2P item
# the forum already holds by the item's own record, and once the forum accepts
# it announces the activity to the followers; a person on another network is
# an author by their own identifier, their activity becoming an item here and
# being announced the same way. A member with no account, and whatever they
# write, stays on Mochi.

GROUP_PUBLIC = "https://www.w3.org/ns/activitystreams#Public"
GROUP_REMOTE = 2000
GROUP_SUMMARY = 5000

def hosted_schema_create():
    """The columns and tables of phase 20, at creation and by the migration
    alike: the group account a forum is published as and its address; the
    activities the group has taken, each against the item it concerns and
    whether it has been announced; and each member's address on the
    fediverse, for the moderators collection and for telling a member's own
    activity from a stranger's."""
    def add(table, column, ddl):
        if not any([c["name"] == column for c in mochi.db.table(table)]):
            mochi.db.execute("alter table " + table + " add column " + column + " " + ddl)
    add("forums", "hosted", "text not null default ''")
    add("forums", "address", "text not null default ''")
    add("votes", "remote", "text not null default ''")
    mochi.db.execute("create table if not exists federation ( id text not null primary key, forum text not null, kind text not null, item text not null default '', remote text not null default '', actor text not null, activity text not null, announced integer not null default 0, created integer not null )")
    mochi.db.execute("create index if not exists federation_item on federation( forum, kind, item )")
    mochi.db.execute("create index if not exists federation_remote on federation( remote )")
    mochi.db.execute("create table if not exists addresses ( forum text not null, member text not null, address text not null, primary key ( forum, member ) )")
    mochi.db.execute("create index if not exists addresses_address on addresses( address )")

# === The group account ===

def group_account(forum):
    """The group account a forum is published as, or None."""
    if not forum or not forum.get("hosted"):
        return None
    acc = mochi.account.get(forum["hosted"])
    return acc if acc and acc.get("kind") == "group" else None

def member_account():
    """The hosted fediverse account the current user publishes to communities
    with: their first, or None."""
    accounts = hosted_accounts()
    return accounts[0] if accounts else None

def group_page(forum, domain):
    """The forum's page on a domain, where forums answers there
    (mochi.app.address): at the domain's root under a route over its whole
    site to forums, never /forums/..., which that route hands forums as an
    action it has none of. '' where a route sends forums' paths elsewhere or
    the domain is not this server's, and the page is left out."""
    base = mochi.app.address(domain) if domain else ""
    if not base:
        return ""
    return base + "/" + forum_fingerprint(forum["id"])

def group_post_page(forum, post_id):
    """A post's page in the forum on the community's domain (group_page), or
    '' where there is none."""
    base = group_page(forum, host_of(forum["address"]))
    return base + "/" + post_id if base else ""

def group_rules(forum, subjects, operations):
    """Whether an access rule grants one of the operations to one of the
    special subjects (* everyone, + signed-in people); core judges a real
    user, so the wildcards are read from the rules themselves."""
    for rule in mochi.access.list.resource("forum/" + forum["id"]) or []:
        if rule.get("subject") in subjects and rule.get("operation") in operations and rule.get("grant", 1) != 0:
            return True
    return False

def group_public(forum):
    """Whether anyone may view the forum, as a public forum's creation grants."""
    return group_rules(forum, ["*"], ["view", "vote", "comment", "post", "moderate", "*"])

def group_restricted(forum):
    """Whether only moderators may post: no grant lets signed-in people or
    everyone post."""
    return not group_rules(forum, ["+", "*"], ["post", "moderate", "*"])

def group_moderators(forum):
    """The fediverse addresses of the forum's moderators: the owner's and
    those of every member granted moderation, where they have published
    through an account of their own."""
    members = {forum_owner(forum["id"]): True}
    for rule in mochi.access.list.resource("forum/" + forum["id"]) or []:
        if rule.get("operation") in ("moderate", "*") and rule.get("grant", 1) != 0 and mochi.text.valid(rule.get("subject", ""), "entity"):
            members[rule["subject"]] = True
    out = []
    for row in mochi.db.rows("select member, address from addresses where forum=?", forum["id"]):
        if row["member"] in members and row["address"] not in out:
            out.append(row["address"])
    return out

def group_refresh(forum_id):
    """Bring the group's document into line with the forum: its name, its
    banner as the summary, its page, its moderators and whether posting is
    restricted. Nothing where the forum is not published."""
    forum = get_forum(forum_id)
    acc = group_account(forum)
    if not acc:
        return
    mochi.account.update(acc["id"], label=forum["name"], summary=text_cut_plain(forum.get("banner", ""), GROUP_SUMMARY), page=group_page(forum, acc.get("domain", "")), moderators=group_moderators(forum), restricted=group_restricted(forum), sensitive=bool(forum.get("sensitive")))

def text_cut_plain(text, limit):
    """The first limit characters of text: Starlark slices strings by bytes,
    which can cut a character in half."""
    points = []
    for c in (text or "").codepoints():
        if len(points) >= limit:
            break
        points.append(c)
    return "".join(points)

def group_address_record(forum_id, member, address):
    """Remember a member's fediverse address, from the activity they
    published; a new one may be a moderator's, so the group's moderators
    collection follows."""
    if not member or not address or not mochi.text.valid(member, "entity"):
        return
    if mochi.db.exists("select 1 from addresses where forum=? and member=? and address=?", forum_id, member, address):
        return
    mochi.db.execute("insert or replace into addresses ( forum, member, address ) values ( ?, ?, ? )", forum_id, member, address)
    group_refresh(forum_id)

def group_member_of(forum_id, address):
    """The Mochi member a fediverse address belongs to in this forum, or ''."""
    row = mochi.db.row("select member from addresses where forum=? and address=?", forum_id, address)
    return row["member"] if row else ""

def group_moderator(forum, address):
    """Whether an address may moderate the forum: a moderator's own account."""
    return bool(address) and address in group_moderators(forum)

def group_person(actor):
    """A person on another network as a name, from their document."""
    found = mochi.account.resolve(actor)
    name = str((found or {}).get("name", "") or (found or {}).get("address", "") or "")
    if not mochi.text.valid(name, "name"):
        name = actor.split("/")[-1] or actor
        if not mochi.text.valid(name, "name"):
            name = mochi.app.label("notifications.mention.author_unknown")
    return name

def host_of(url):
    rest = str(url or "").split("://", 1)
    return rest[1].split("/", 1)[0].lower() if len(rest) == 2 else ""

def remote_ok(value):
    """A record id on the fediverse: a web address within length."""
    value = str(value or "")
    return bool(value) and len(value) <= GROUP_REMOTE and (value.startswith("https://") or value.startswith("http://"))

def object_id(value):
    if type(value) == "dict":
        return str(value.get("id", "") or "")
    return str(value or "")

# === Publishing a forum ===

def publish_forum(a):
    """The forum an action names, when the caller manages it, else None
    having answered."""
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return None
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return None
    if is_community(forum) or not owned(forum["id"]) or not check_access(a, forum["id"], "manage"):
        a.error.label(403, "errors.not_allowed")
        return None
    return forum

def publish_state(forum):
    """What the settings page shows of a forum's community: whether it is
    published and at what address, whether the server hosts accounts on the
    fediverse, which a new community needs, the domains a name may be taken on
    and the owner's handles a name may sit under."""
    acc = group_account(forum)
    state = {"published": bool(acc), "offered": "fediverse" in (mochi.account.networks() or []), "address": forum.get("address", ""), "identifier": acc.get("identifier", "") if acc else "", "domains": mochi.handle.domains() or [], "handles": []}
    held = mochi.handle.list() or {}
    for h in held.get("handles", []) or []:
        if h.get("kind") == "handle" and not h.get("parent"):
            state["handles"].append({"name": h["name"], "domain": h["domain"]})
    return state

def action_publish_get(a):
    forum = publish_forum(a)
    if not forum:
        return
    return {"data": publish_state(forum)}

# Why core may refuse a community's name, each with a label.
COMMUNITY_NAME_REASONS = ["invalid", "domain", "blocked", "protected", "taken", "parent", "limit"]

def action_publish_set(a):
    """Publish the forum as a community on a name: a bare name counts against
    the owner's limit, a name under a handle they hold is free (decision 41).
    The group account is made on it and the members told its address."""
    forum = publish_forum(a)
    if not forum:
        return
    if forum.get("hosted"):
        a.error.label(400, "errors.already_published")
        return
    if not group_public(forum):
        a.error.label(400, "errors.forum_not_public")
        return
    name = (a.input("name", "") or "").strip().lower()
    domain = (a.input("domain", "") or "").strip().lower()
    available = mochi.handle.available(name, domain=domain, kind="community") or {}
    if not available.get("available"):
        # A reason core adds later than these labels reads as the general one.
        reason = available.get("reason")
        if reason not in COMMUNITY_NAME_REASONS:
            reason = "invalid"
        a.error.label(400, "errors.community_name_" + reason)
        return
    reserved = mochi.handle.reserve(name, domain=domain, kind="community")
    if not reserved:
        a.error.label(502, "errors.community_not_published")
        return
    made = mochi.account.add("fediverse", handle=reserved["name"], domain=reserved["domain"], kind="group", label=forum["name"])
    acc = mochi.account.get(made["id"]) if made and made.get("id") else None
    if not acc or not acc.get("url"):
        mochi.handle.release(reserved["name"], domain=reserved["domain"])
        a.error.label(502, "errors.community_not_published")
        return
    mochi.db.execute("update forums set hosted=?, address=?, updated=? where id=?", acc["id"], acc["url"], mochi.time.now(), forum["id"])
    group_refresh(forum["id"])
    broadcast_event(forum["id"], "update", {"address": acc["url"]})
    return {"data": publish_state(get_forum(forum["id"]))}

def action_publish_clear(a):
    """Withdraw the community: its followers are told it is gone, its name is
    freed and the members told. Step-up gated, as core gates removing a
    hosted account: what it published and its followers do not come back."""
    forum = publish_forum(a)
    if not forum:
        return
    acc = group_account(forum)
    if acc and not mochi.user.session.reauthenticate(a.input("token", "")):
        return a.error.label(400, "errors.reauthentication_required")
    if acc:
        identifier = str(acc.get("identifier", "")).lstrip("@")
        name, _, domain = identifier.partition("@")
        mochi.account.remove(acc["id"])
        if name and domain:
            mochi.handle.release(name, domain=domain)
    mochi.db.execute("update forums set hosted='', address='', updated=? where id=?", mochi.time.now(), forum["id"])
    mochi.db.execute("delete from federation where forum=?", forum["id"])
    broadcast_event(forum["id"], "update", {"address": ""})
    return {"data": publish_state(get_forum(forum["id"]))}

def group_unpublish(forum):
    """A deleted forum takes its community with it."""
    acc = group_account(forum)
    if acc:
        identifier = str(acc.get("identifier", "")).lstrip("@")
        name, _, domain = identifier.partition("@")
        mochi.account.remove(acc["id"])
        if name and domain:
            mochi.handle.release(name, domain=domain)
    mochi.db.execute("delete from federation where forum=?", forum["id"])
    mochi.db.execute("delete from addresses where forum=?", forum["id"])

# === What a member publishes, from their own server ===

def group_object(forum, kind, body, title="", link="", parent="", sensitive=0, language=""):
    """A post as a Page or a comment as a Note, in the form communities take:
    the text as HTML with its markdown source, addressed to the public with
    the community told and named as the audience, marked sensitive and with
    its language where the post is."""
    rendered = mochi.text.fediverse(body or "")
    object = {
        "type": kind,
        "content": rendered["html"],
        "mediaType": "text/html",
        "source": {"content": body or "", "mediaType": "text/markdown"},
        "to": [GROUP_PUBLIC],
        "cc": [forum["address"]],
        "audience": forum["address"],
    }
    if kind == "Page":
        object["name"] = title
        object["commentsEnabled"] = True
        if link:
            object["attachment"] = [{"type": "Link", "href": link}]
    else:
        object["inReplyTo"] = parent
    return object_mark(object, sensitive or forum.get("sensitive", 0), language)

def group_publish_post(forum, member, post_id, title, body, link):
    """Publish the member's post to the community as their own account, and
    answer (remote, address): the record's id and the account's, both '' where
    the forum is not published or the member has no account."""
    if not forum or not forum.get("address"):
        return ("", "")
    acc = member_account()
    if not acc:
        return ("", "")
    marks = mochi.db.row("select sensitive, language from posts where id=?", post_id) or {}
    page = group_object(forum, "Page", body, title=title, link=link, sensitive=marks.get("sensitive", 0), language=marks.get("language", ""))
    address = group_post_page(forum, post_id)
    if address:
        page["url"] = address
    # The post's own id, so the group keys the record to the item when the
    # record arrives before the event (as feeds names a comment), and the
    # member's, so the account's own signature says whose it is (group_claim).
    page["mochi:post"] = post_id
    page["mochi:member"] = member_digest(member, post_id)
    result = mochi.account.object.create(acc["id"], page, key="forum|" + post_id)
    if not result or not result.get("id"):
        return ("", "")
    mochi.db.execute("update posts set remote=? where id=?", str(result["id"]), post_id)
    group_address_record(forum["id"], member, acc["url"])
    return (str(result["id"]), acc["url"])

def group_publish_comment(forum, member, comment_id, post_id, parent_id, body):
    """Publish the member's comment as a Note in reply to the parent's record."""
    if not forum or not forum.get("address"):
        return ("", "")
    acc = member_account()
    if not acc:
        return ("", "")
    parent = None
    if parent_id:
        parent = mochi.db.row("select remote from comments where id=?", parent_id)
    else:
        parent = mochi.db.row("select remote from posts where id=?", post_id)
    if not parent or not parent.get("remote"):
        return ("", "")
    note = group_object(forum, "Note", body, parent=parent["remote"])
    note["mochi:comment"] = comment_id
    note["mochi:member"] = member_digest(member, comment_id)
    result = mochi.account.object.create(acc["id"], note, key="comment|" + comment_id)
    if not result or not result.get("id"):
        return ("", "")
    mochi.db.execute("update comments set remote=? where id=?", str(result["id"]), comment_id)
    group_address_record(forum["id"], member, acc["url"])
    return (str(result["id"]), acc["url"])

def group_publish_edit(forum, member, kind, item):
    """Carry the member's edit to their record on the community."""
    if not forum or not forum.get("address") or not item or not item.get("remote"):
        return
    acc = member_account()
    if not acc or host_of(item["remote"]) != host_of(acc["url"]):
        return
    if kind == "post":
        marks = mochi.db.row("select sensitive, language from posts where remote=?", item["remote"]) or {}
        object = group_object(forum, "Page", item["body"], title=item["title"], link=item.get("url", ""), sensitive=marks.get("sensitive", 0), language=marks.get("language", ""))
    else:
        parent = mochi.db.row("select remote from comments where id=?", item["parent"]) if item.get("parent") else mochi.db.row("select remote from posts where id=?", item["post"])
        object = group_object(forum, "Note", item["body"], parent=parent["remote"] if parent else "")
    mochi.account.object.update(acc["id"], item["remote"], object)

def group_publish_delete(forum, remote):
    """Take the member's record back from the community."""
    if not forum or not forum.get("address") or not remote:
        return
    acc = member_account()
    if not acc or host_of(remote) != host_of(acc["url"]):
        return
    mochi.account.object.delete(acc["id"], remote)

def group_vote_remote(kind, item_id, voter):
    """The id of the Like or Dislike a member's vote went out as, or ''."""
    if kind == "post":
        row = mochi.db.row("select remote from votes where post=? and comment='' and voter=?", item_id, voter)
    else:
        row = mochi.db.row("select remote from votes where comment=? and voter=?", item_id, voter)
    return row["remote"] if row and row.get("remote") else ""

def group_publish_vote(forum, member, kind, item_id, remote, vote, before="", account=None):
    """Carry the member's vote to the community: a Like or Dislike of the
    record, the vote before it (the one that went out as before) undone
    first; no vote undoes alone. From the account given, else the member's
    first."""
    if not forum or not forum.get("address") or not remote:
        return
    acc = account or member_account()
    if not acc:
        return
    if before:
        mochi.account.activity(acc["id"], {"type": "Undo", "object": {"id": before, "type": "Like", "actor": acc["url"], "object": remote}, "audience": forum["address"], "to": [forum["address"]]})
    sent = ""
    if vote in ("up", "down"):
        result = mochi.account.activity(acc["id"], {"type": "Like" if vote == "up" else "Dislike", "object": remote, "audience": forum["address"], "to": [forum["address"]]})
        sent = str(result["id"]) if result and result.get("id") else ""
    if kind == "post":
        mochi.db.execute("update votes set remote=? where post=? and comment='' and voter=?", sent, item_id, member)
    else:
        mochi.db.execute("update votes set remote=? where comment=? and voter=?", sent, item_id, member)
    group_address_record(forum["id"], member, acc["url"])

def group_moderate(forum, member, activity, told=[]):
    """Carry a moderator's act to the community as their own account: the
    group announces it once it has checked them. Nothing without an account,
    which leaves the act to Mochi alone (decision 28). Those told are sent it
    directly as well."""
    if not forum or not forum.get("address"):
        return
    acc = member_account()
    if not acc:
        return
    activity["audience"] = forum["address"]
    activity["to"] = [GROUP_PUBLIC]
    activity["cc"] = [forum["address"]] + [person for person in told if person != forum["address"]]
    if type(activity.get("object")) == "dict" and not activity["object"].get("actor"):
        activity["object"]["actor"] = acc["url"]
    mochi.account.activity(acc["id"], activity)
    group_address_record(forum["id"], member, acc["url"])

def group_moderate_item(forum, member, action, kind, item_id, reason=""):
    """A moderator's act on a post or comment, as the network names it."""
    table = "posts" if kind == "post" else "comments"
    row = mochi.db.row("select remote from " + table + " where id=?", item_id)
    remote = row["remote"] if row and row.get("remote") else ""
    if not remote:
        return
    if action == "lock":
        activity = {"type": "Lock", "object": remote}
    elif action == "unlock":
        activity = {"type": "Undo", "object": group_undone(forum, kind, item_id, "Lock", remote) or {"type": "Lock", "object": remote}}
    elif action == "remove":
        activity = {"type": "Delete", "object": remote, "summary": reason or ""}
    elif action == "restore":
        activity = {"type": "Undo", "object": group_undone(forum, kind, item_id, "Delete", remote) or {"type": "Delete", "object": remote, "summary": reason or ""}}
    elif action == "pin":
        activity = {"type": "Add", "object": remote, "target": forum["address"] + "/featured"}
    elif action == "unpin":
        activity = {"type": "Remove", "object": remote, "target": forum["address"] + "/featured"}
    else:
        return
    group_moderate(forum, member, activity)

def group_moderate_user(forum, member, action, target, reason="", expires=None):
    """A restriction on a member as a Block of their address, lifted by an Undo:
    a Mochi member's fediverse account, or the actor a person from another
    network is a member by."""
    row = mochi.db.row("select address from addresses where forum=? and member=?", forum["id"], target)
    address = row["address"] if row else (target if remote_ok(target) else "")
    if not address:
        return
    if action == "restrict":
        activity = {"type": "Block", "object": address, "target": forum["address"], "summary": reason or "", "removeData": False}
        if expires:
            activity["endTime"] = mochi.time.local(int(expires), "rfc3339", timezone="UTC")
    else:
        activity = {"type": "Undo", "object": group_undone(forum, "user", "", "Block", address) or {"type": "Block", "object": address, "target": forum["address"]}}
    # The person is told directly, as Lemmy tells them: a ban unsubscribes
    # them, and their server then refuses whatever the community announces
    # if they were its only subscriber there, the lifting of the ban among it.
    group_moderate(forum, member, activity, told=[address])

def group_follow_drop(forum, person):
    """A person the community bans no longer follows it, as Lemmy unsubscribes
    whoever its communities ban, so nothing more is announced to them: a Mochi
    member by their fediverse account, a person from another network by their
    address. Nothing where the forum is not published here, or on a core
    without the call."""
    acc = group_account(forum)
    if not acc or not hasattr(mochi.account, "follower"):
        return
    row = mochi.db.row("select address from addresses where forum=? and member=?", forum["id"], person)
    address = row["address"] if row else (person if remote_ok(person) else "")
    if address:
        mochi.account.follower.remove(acc["id"], address)

def group_undone(forum, kind, item, wanted, object):
    """The moderator's act an Undo takes back, whole as the group took it:
    Lemmy reads an Undo's object as that activity, id and all. None when the
    group kept none, as for an act from before the forum was a community."""
    for row in mochi.db.rows("select activity from federation where forum=? and kind=? and item=? order by created desc", forum["id"], kind, item) or []:
        activity = json.decode(row["activity"], None)
        if type(activity) == "dict" and activity.get("type") == wanted and object_id(activity.get("object")) == object:
            activity.pop("@context", None)
            return activity
    return None

# === Announcing ===

def federation_store(forum, kind, item, remote, actor, activity):
    """Remember an activity the group has taken, against its item. Answers
    False when the activity was taken before."""
    id = object_id(activity.get("id"))
    if not id:
        return False
    if mochi.db.exists("select 1 from federation where id=?", id):
        return False
    mochi.db.execute("insert into federation ( id, forum, kind, item, remote, actor, activity, created ) values ( ?, ?, ?, ?, ?, ?, ?, ? )",
        id, forum["id"], kind, item or "", remote or "", actor, json.encode(activity), mochi.time.now())
    return True

def group_announce(forum, activity):
    """Announce an accepted activity to the followers, once."""
    acc = group_account(forum)
    id = object_id(activity.get("id"))
    if not acc or not id:
        return
    row = mochi.db.row("select announced from federation where id=?", id)
    if row and row["announced"]:
        return
    mochi.account.announce(acc["id"], id, activity=activity)
    mochi.db.execute("update federation set announced=? where id=?", mochi.time.now(), id)

def group_announce_item(forum, kind, item_id):
    """Announce every activity waiting on an item the forum has now accepted:
    its creation, and anything that came after it."""
    if not forum or not forum.get("hosted"):
        return
    table = "posts" if kind == "post" else "comments"
    row = mochi.db.row("select status, remote from " + table + " where id=?", item_id)
    if not row or row["status"] != "approved":
        return
    for waiting in mochi.db.rows("select activity from federation where forum=? and kind=? and item=? and announced=0 order by created", forum["id"], kind, item_id):
        activity = json.decode(waiting["activity"], None)
        if type(activity) == "dict":
            group_announce(forum, activity)

def group_item_bind(forum, kind, item_id, remote):
    """An item the forum has now holds its record: the activities that arrived
    for the record before the item are its."""
    if not remote:
        return
    mochi.db.execute("update federation set item=? where forum=? and kind=? and remote=? and item=''", item_id, forum["id"], kind, remote)

# === A member's claim to a record ===
#
# A member whose server published their post or comment to the community as
# their own fediverse account says so in their submit: the account's address
# and the record's id. Both are their word alone until the group's inbox,
# which takes an activity only as signed by its actor, holds the account's
# Create of that record naming this very item (mochi:post or mochi:comment).
# Until then the address binds nothing - bound, it would make the account's
# own later activities the member's and its votes uncounted - and the record
# is held as the address's claim, by which no activity finds the row.

def remote_held(forum_id, remote, id=""):
    """Whether a post or comment of the forum other than id holds a record:
    one row answers for each record, as the group's lookups take the first
    they meet."""
    return mochi.db.exists("select 1 from posts where forum=? and remote=? and id!=? union all select 1 from comments where forum=? and remote=? and id!=?", forum_id, remote, id, forum_id, remote, id)

def group_published(forum, kind, id, member, address, remote):
    """Whether the group's inbox holds address's Create of the record remote,
    naming the item id of kind as its own (group_names)."""
    for row in mochi.db.rows("select activity from federation where forum=? and kind=? and actor=? and remote=? and item in ('', ?)", forum["id"], kind, address, remote, id) or []:
        activity = json.decode(row["activity"], None)
        if type(activity) != "dict" or activity.get("type") != "Create":
            continue
        object = activity.get("object")
        if type(object) == "dict" and object_id(object.get("id")) == remote and group_names(object, kind, id, member):
            return True
    return False

def member_digest(member, id):
    """What a member's record carries as mochi:member: a digest of the member
    and the item, which the group checks against whoever submits the item, so
    the public record does not name the member's Mochi identity."""
    return mochi.crypto.hash.sha256(member + " " + id)

def group_names(object, kind, id, member):
    """Whether a member's record names the item id of kind as its own, and
    names member as the one whose it is (member_digest). A record that names
    no member (mochi:member), as a joined account's post into a community
    carries, names no one to hand the item to."""
    if str(object.get("mochi:" + kind, "") or "") != id:
        return False
    return object.get("mochi:member") == member_digest(member, id)

def group_claim(forum, kind, id, sender, address, remote):
    """What a member's submit of item id may hold of the record it says their
    account address published, as (remote, claim): the record bound and
    nothing claimed where the group's inbox holds the account's Create of it
    naming the item, the address then recorded as the member's; the record
    held as the address's claim where it does not yet; neither where the
    record is not on the account's server, another row of the forum holds it
    or the address is another member's."""
    if not remote_ok(address) or not remote_ok(remote) or host_of(remote) != host_of(address):
        return ("", "")
    if group_member_of(forum["id"], address) not in ("", sender) or remote_held(forum["id"], remote, id):
        return ("", "")
    if group_published(forum, kind, id, sender, address, remote):
        group_address_record(forum["id"], sender, address)
        group_item_bind(forum, kind, id, remote)
        return (remote, "")
    return (remote, address)

def group_confirm(forum, kind, row, actor, object):
    """A record's Create reaching the group's inbox for the row holding it:
    the row's claim, where it has one, confirmed when the actor is the account
    claimed, the object names the row as its item and the account is no other
    member's, the account then recorded as the row's member's; else let go,
    the record no longer the row's. Answers whether the row keeps it."""
    if not row.get("claim"):
        return True
    table = "posts" if kind == "post" else "comments"
    if row["claim"] == actor and group_names(object, kind, row["id"], row["member"]) and group_member_of(forum["id"], actor) in ("", row["member"]):
        mochi.db.execute("update " + table + " set claim='' where id=?", row["id"])
        group_address_record(forum["id"], row["member"], actor)
        # The members were sent the item without its record; an approved
        # item's create, sent again, gives it them.
        if row["status"] == "approved":
            row = mochi.db.row("select * from " + table + " where id=?", row["id"])
            broadcast_event(forum["id"], kind + "/create", post_wire(row) if kind == "post" else comment_wire(row))
        return True
    mochi.db.execute("update " + table + " set remote='', claim='' where id=?", row["id"])
    return False

# === What arrives at the group's inbox ===

def function_activitypub_receive(context, account, activities):
    """The activities core's engine queued for a group account, each verified
    as from the actor it names; for a person's account, what the communities
    it has joined announce (phase 21) and the votes sent it on what it
    published to a forum the user hosts."""
    forum = mochi.db.row("select * from forums where hosted=?", account)
    if not forum:
        joined_receive(account, activities)
        authored_receive(account, activities)
        return None
    if not owned(forum["id"]):
        return None
    for item in activities or []:
        if type(item) != "dict":
            continue
        actor = str(item.get("actor", "") or "")
        kind = str(item.get("type", "") or "")
        activity = item.get("activity")
        if type(activity) != "dict" or not actor or not remote_ok(actor):
            continue
        if host_of(actor) != host_of(object_id(activity.get("id"))):
            continue
        if kind == "Create":
            group_received_create(forum, actor, activity)
        elif kind == "Update":
            group_received_update(forum, actor, activity)
        elif kind == "Delete":
            group_received_delete(forum, actor, activity)
        elif kind in ("Like", "Dislike"):
            group_received_vote(forum, actor, activity, "up" if kind == "Like" else "down")
        elif kind == "Undo":
            group_received_undo(forum, actor, activity)
        elif kind in ("Lock", "Add", "Remove", "Block"):
            group_received_moderation(forum, actor, activity)
        elif kind == "Flag":
            group_received_flag(forum, actor, activity)
    return None

def group_text(object):
    """An object's text as markdown: its markdown source where it names one,
    else its HTML made safe."""
    source = object.get("source")
    if type(source) == "dict" and str(source.get("mediaType", "")).startswith("text/markdown") and str(source.get("content", "") or "").strip():
        return str(source["content"])
    return mochi.text.clean(str(object.get("content", "") or ""))

def group_link(object):
    """The link a Page carries: its first Link attachment, or its first Image
    attachment, which is how Lemmy carries an image post's image (the Page's
    own image is only the thumbnail), else nothing."""
    for attachment in object.get("attachment") or []:
        if type(attachment) != "dict":
            continue
        if attachment.get("type") == "Link" and remote_ok(attachment.get("href")):
            return safe_web_link(str(attachment["href"]))
        if attachment.get("type") == "Image" and remote_ok(attachment.get("url")):
            return safe_web_link(str(attachment["url"]))
    return ""

def group_named_id(named):
    """The id a Mochi member's record names for its item, when it is one and
    free, else a new id: a member's event arriving after their record then
    finds its row. Free means no post and no comment has it: a post and a
    comment share one id space for what hangs on them."""
    named = str(named or "")
    if mochi.text.valid(named, "id") and not identifier_held(named):
        return named
    return mochi.uid()

def group_allowed(forum, actor, operation):
    """Whether a person may act on the forum: its access rules, as a Mochi
    member's are judged, and no restriction on them."""
    if check_restriction(forum["id"], actor, operation):
        return False
    return check_event_access(actor, forum["id"], operation)

def group_received_create(forum, actor, activity):
    """A Page or a Note addressed to the community: a member's own, matched
    to the item their server sent over P2P; or a stranger's, which becomes an
    item by their identifier under the forum's rules."""
    object = activity.get("object")
    if type(object) != "dict":
        return
    remote = object_id(object.get("id"))
    kind = str(object.get("type", "") or "")
    if not remote_ok(remote) or host_of(remote) != host_of(actor) or object_id(object.get("attributedTo")) not in ("", actor):
        return
    post = mochi.db.row("select * from posts where forum=? and remote=?", forum["id"], remote)
    if post and group_confirm(forum, "post", post, actor, object):
        if federation_store(forum, "post", post["id"], remote, actor, activity):
            group_announce_item(forum, "post", post["id"])
        return
    comment = mochi.db.row("select * from comments where forum=? and remote=?", forum["id"], remote)
    if comment and group_confirm(forum, "comment", comment, actor, object):
        if federation_store(forum, "comment", comment["id"], remote, actor, activity):
            group_announce_item(forum, "comment", comment["id"])
        return
    if group_member_of(forum["id"], actor):
        # A member's record before their own event: kept against the record,
        # bound to the item when it lands.
        federation_store(forum, "post" if kind in ("Page", "Article") else "comment", "", remote, actor, activity)
        return
    if kind in ("Page", "Article"):
        group_post_from_network(forum, actor, object, activity)
    elif kind == "Note":
        group_comment_from_network(forum, actor, object, activity)

def group_post_from_network(forum, actor, page, activity):
    """A post by a person on another network."""
    if not group_allowed(forum, actor, "post"):
        return
    title = str(page.get("name", "") or "")
    body = group_text(page)
    if not mochi.text.valid(title, "name") or not mochi.text.valid(body, "text"):
        return
    if check_rate_limit(forum, actor, "post"):
        return
    remote = object_id(page.get("id"))
    status = status_initial(forum, actor, "post", check_event_access(actor, forum["id"], "moderate"))
    name = group_person(actor)
    post_id = group_named_id(page.get("mochi:post"))
    link = group_link(page) or joined_image(page)
    # The marks go in with the row, so the members' post/create carries them.
    sensitive, language = object_marks(page)
    post_land(forum, actor, name, post_id, title, body, status, [], card=link_card(link) if link else ("", "", ""), remote=remote, sensitive=sensitive, language=language)
    if federation_store(forum, "post", post_id, remote, actor, activity):
        group_announce_item(forum, "post", post_id)

def group_comment_from_network(forum, actor, note, activity):
    """A comment by a person on another network, under the post or comment
    its inReplyTo names."""
    parent_remote = object_id(note.get("inReplyTo"))
    if not parent_remote:
        return
    post = mochi.db.row("select * from posts where forum=? and remote=? and claim=''", forum["id"], parent_remote)
    parent_id = ""
    if not post:
        parent = mochi.db.row("select * from comments where forum=? and remote=? and claim=''", forum["id"], parent_remote)
        if not parent:
            return
        parent_id = parent["id"]
        post = mochi.db.row("select * from posts where forum=? and id=?", forum["id"], parent["post"])
        if not post:
            return
    if post.get("locked") or not group_allowed(forum, actor, "comment"):
        return
    body = group_text(note)
    if not mochi.text.valid(body, "text"):
        return
    if check_rate_limit(forum, actor, "comment"):
        return
    remote = object_id(note.get("id"))
    status = status_initial(forum, actor, "comment", check_event_access(actor, forum["id"], "moderate"))
    name = group_person(actor)
    comment_id = group_named_id(note.get("mochi:comment"))
    now = mochi.time.now()
    mochi.db.execute("replace into comments ( id, forum, post, parent, member, name, body, status, hidden, created, remote ) values ( ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? )",
        comment_id, forum["id"], post["id"], parent_id, actor, name, body, status, status_hidden(status), now, remote)
    mochi.db.execute("update posts set updated=? where id=?", now, post["id"])
    recount_post_comments(post["id"])
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
    if status == "approved":
        mochi.db.commit.fire("comments", "insert", comment_id)
        broadcast_event(forum["id"], "comment/create", comment_wire(mochi.db.row("select * from comments where id=?", comment_id)))
        notify_activity(forum, forum_owner(forum["id"]), post, {"id": comment_id, "parent": parent_id, "member": actor, "name": name, "body": body})
    elif status == "pending":
        notify_moderators(forum["id"], "pending/comment", {"author": name, "post": post.get("title") or ""}, actor, source_id=comment_id)
    if federation_store(forum, "comment", comment_id, remote, actor, activity):
        group_announce_item(forum, "comment", comment_id)

def group_item_of(forum, remote):
    """The post or comment a record is, as (kind, row), or (None, None). A
    record a member's submit only claims is nobody's yet (group_claim)."""
    if not remote_ok(remote):
        return (None, None)
    post = mochi.db.row("select * from posts where forum=? and remote=? and claim=''", forum["id"], remote)
    if post:
        return ("post", post)
    comment = mochi.db.row("select * from comments where forum=? and remote=? and claim=''", forum["id"], remote)
    if comment:
        return ("comment", comment)
    return (None, None)

def group_author(forum, item, actor):
    """Whether an actor is the item's author: by their identifier, or as the
    member whose address it is."""
    return item["member"] == actor or (bool(item["member"]) and group_member_of(forum["id"], actor) == item["member"])

def group_received_update(forum, actor, activity):
    """An author's edit of their own record."""
    object = activity.get("object")
    if type(object) != "dict":
        return
    remote = object_id(object.get("id"))
    kind, item = group_item_of(forum, remote)
    if not kind or not group_author(forum, item, actor) or item.get("status") == "removed":
        return
    # Under the access and restrictions a new item of theirs would meet.
    if not group_allowed(forum, actor, kind):
        return
    body = group_text(object)
    if not mochi.text.valid(body, "text"):
        return
    now = mochi.time.now()
    if kind == "post":
        title = str(object.get("name", "") or item["title"])
        if not mochi.text.valid(title, "name"):
            return
        if group_member_of(forum["id"], actor) != item["member"]:
            # A stranger's edit is applied here; a member's own came by P2P.
            sensitive, language = object_marks(object)
            mochi.db.execute("update posts set title=?, body=?, sensitive=?, language=?, updated=?, edited=? where id=?", title, body, sensitive, language, now, now, item["id"])
            link = group_link(object) or joined_image(object)
            card = post_link_apply(item["id"], link) if link != (item.get("url") or "") else (item.get("url", ""), item.get("thumbnail", ""), item.get("embed", ""))
            broadcast_event(forum["id"], "post/edit", link_fields({"id": item["id"], "title": title, "body": body, "edited": now}, card))
            mochi.db.commit.fire("posts", "update", item["id"])
    else:
        if group_member_of(forum["id"], actor) != item["member"]:
            mochi.db.execute("update comments set body=?, edited=? where id=?", body, now, item["id"])
            broadcast_event(forum["id"], "comment/edit", {"id": item["id"], "post": item["post"], "body": body, "edited": now})
            mochi.db.commit.fire("comments", "update", item["id"])
    if federation_store(forum, kind, item["id"], remote, actor, activity):
        group_announce_item(forum, kind, item["id"])

def group_received_delete(forum, actor, activity):
    """An author's deletion of their record, or a moderator's removal of
    another's with the reason as the summary."""
    remote = object_id(activity.get("object"))
    kind, item = group_item_of(forum, remote)
    if not kind:
        # An item already gone here: the owner's own deletion drops the row
        # before their Delete reaches the group. The author's Delete still
        # goes to those the community announced the item to.
        taken = mochi.db.row("select kind from federation where forum=? and remote=? and actor=? and announced>0", forum["id"], remote, actor)
        if taken and federation_store(forum, taken["kind"], "", remote, actor, activity):
            group_announce(forum, activity)
        return
    if group_author(forum, item, actor):
        if group_member_of(forum["id"], actor) != item["member"]:
            group_item_delete(forum, kind, item)
        if federation_store(forum, kind, item["id"], remote, actor, activity):
            group_announce(forum, activity)
        return
    if not group_moderator(forum, actor):
        return
    reason = cap_text(str(activity.get("summary", "") or ""))
    moderator = group_member_of(forum["id"], actor) or actor
    if item.get("status") != "removed":
        group_item_remove(forum, kind, item, moderator, reason)
    if federation_store(forum, kind, item["id"], remote, actor, activity):
        group_announce(forum, activity)

def group_item_delete(forum, kind, item):
    """A stranger's deletion of their own post or comment, as the owner's
    delete does: a comment's replies go with it."""
    if kind == "post":
        post_purge(forum["id"], item["id"])
        broadcast_event(forum["id"], "post/delete", {"id": item["id"]})
    else:
        ids = comment_purge(forum["id"], item)
        broadcast_event(forum["id"], "comment/delete", {"ids": ids, "post": item["post"]})

def group_item_remove(forum, kind, item, moderator, reason):
    """A moderator's removal, as the owner's remove action does it."""
    if kind == "post":
        reason = post_status_set(forum["id"], item, "removed", moderator, reason, moderator)
    else:
        reason = comment_status_set(forum["id"], item, "removed", moderator, reason, moderator)
    log_moderation(forum["id"], moderator, "remove", kind, item["id"], item["member"], reason)
    notify_moderation_action(forum["id"], item["member"], "remove", kind, reason, target_id=item["id"])
    broadcast_event(forum["id"], kind + "/remove", {"id": item["id"], "post": item.get("post", ""), "remover": moderator, "reason": reason})

def group_received_vote(forum, actor, activity, vote):
    """A Like or Dislike of a record: a member's own is announced, having come
    by P2P already; a stranger's is cast by their identifier."""
    remote = object_id(activity.get("object"))
    kind, item = group_item_of(forum, remote)
    if not kind:
        return
    if not group_member_of(forum["id"], actor):
        if not group_allowed(forum, actor, "vote"):
            return
        group_vote_apply(forum, kind, item, actor, vote)
    if federation_store(forum, kind, item["id"], remote, actor, activity):
        group_announce_item(forum, kind, item["id"])

def group_vote_apply(forum, kind, item, voter, vote):
    now = mochi.time.now()
    if kind == "post":
        if vote:
            mochi.db.execute("replace into votes ( forum, post, comment, voter, vote ) values ( ?, ?, '', ?, ? )", forum["id"], item["id"], voter, vote)
        else:
            mochi.db.execute("delete from votes where post=? and comment='' and voter=?", item["id"], voter)
        recount_post_votes(item["id"])
        mochi.db.execute("update posts set updated=? where id=?", now, item["id"])
        mochi.db.commit.fire("posts", "update", item["id"])
        counts = mochi.db.row("select up, down from posts where id=?", item["id"])
        broadcast_event(forum["id"], "post/update", {"id": item["id"], "up": counts["up"], "down": counts["down"]})
        broadcast_websocket(forum["id"], {"type": "post/update", "forum": forum["id"], "post": item["id"], "sender": voter})
    else:
        if vote:
            mochi.db.execute("replace into votes ( forum, post, comment, voter, vote ) values ( ?, ?, ?, ?, ? )", forum["id"], item["post"], item["id"], voter, vote)
        else:
            mochi.db.execute("delete from votes where comment=? and voter=?", item["id"], voter)
        recount_comment_votes(item["id"])
        mochi.db.commit.fire("comments", "update", item["id"])
        counts = mochi.db.row("select up, down from comments where id=?", item["id"])
        broadcast_event(forum["id"], "comment/update", {"id": item["id"], "post": item["post"], "up": counts["up"], "down": counts["down"]})
        broadcast_websocket(forum["id"], {"type": "comment/update", "forum": forum["id"], "post": item["post"], "comment": item["id"], "sender": voter})
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])

def group_received_undo(forum, actor, activity):
    """The undoing of a vote, a lock, a removal or a block."""
    inner = activity.get("object")
    if type(inner) != "dict":
        return
    kind = str(inner.get("type", "") or "")
    if kind in ("Like", "Dislike"):
        remote = object_id(inner.get("object"))
        item_kind, item = group_item_of(forum, remote)
        if not item_kind:
            return
        if not group_member_of(forum["id"], actor):
            group_vote_apply(forum, item_kind, item, actor, "")
        if federation_store(forum, item_kind, item["id"], remote, actor, activity):
            group_announce_item(forum, item_kind, item["id"])
    elif kind in ("Lock", "Delete", "Block"):
        group_received_moderation(forum, actor, activity)

def group_received_moderation(forum, actor, activity):
    """A moderator's act from their own account - a Lock, a pin or a
    moderator through Add and Remove, a Block of a member, and the Undo of
    each - applied where it has not been and announced."""
    if not group_moderator(forum, actor):
        return
    moderator = group_member_of(forum["id"], actor) or actor
    kind = str(activity.get("type", "") or "")
    inner = activity.get("object") if kind == "Undo" and type(activity.get("object")) == "dict" else None
    acted = str(inner.get("type", "") or "") if inner else kind
    object = object_id(inner.get("object") if inner else activity.get("object"))
    target = str((inner or activity).get("target", "") or "")
    now = mochi.time.now()
    item_kind, item = group_item_of(forum, object)
    if acted == "Lock" and item_kind == "post":
        locked = 0 if inner else 1
        if bool(item.get("locked")) != bool(locked):
            mochi.db.execute("update posts set locked=?, updated=? where id=?", locked, now, item["id"])
            log_moderation(forum["id"], moderator, "lock" if locked else "unlock", "post", item["id"], item["member"], "")
            broadcast_event(forum["id"], "post/lock", {"id": item["id"], "locked": bool(locked)})
            broadcast_websocket(forum["id"], {"type": "post/lock", "forum": forum["id"], "post": item["id"], "locked": bool(locked), "sender": moderator})
    elif acted == "Delete" and item_kind and inner:
        if item.get("status") == "removed":
            table = "posts" if item_kind == "post" else "comments"
            mochi.db.execute("update " + table + " set status='approved', remover=null, reason='' where id=?", item["id"])
            if item_kind == "comment":
                recount_post_comments(item["post"])
            log_moderation(forum["id"], moderator, "restore", item_kind, item["id"], item["member"], "")
            broadcast_event(forum["id"], item_kind + "/restore", {"id": item["id"], "post": item.get("post", "")})
    elif acted in ("Add", "Remove") and target.endswith("/featured") and item_kind == "post":
        pinned = 1 if acted == "Add" else 0
        if bool(item.get("pinned")) != bool(pinned):
            mochi.db.execute("update posts set pinned=? where id=?", pinned, item["id"])
            log_moderation(forum["id"], moderator, "pin" if pinned else "unpin", "post", item["id"], item["member"], "")
            broadcast_event(forum["id"], "post/pin", {"id": item["id"], "pinned": bool(pinned)})
            broadcast_websocket(forum["id"], {"type": "post/pin", "forum": forum["id"], "post": item["id"], "pinned": bool(pinned), "sender": moderator})
    elif acted == "Block":
        subject = group_member_of(forum["id"], object) or object
        if inner:
            mochi.db.execute("delete from restrictions where forum=? and user=?", forum["id"], subject)
            log_moderation(forum["id"], moderator, "unrestrict", "user", subject, subject, "")
        else:
            reason = cap_text(str(activity.get("summary", "") or ""))
            expires = mochi.time.parse(str(activity.get("endTime", ""))) if activity.get("endTime") else None
            mochi.db.execute("replace into restrictions (forum, user, type, reason, moderator, expires, created) values (?, ?, 'banned', ?, ?, ?, ?)", forum["id"], subject, reason, moderator, expires or None, now)
            log_moderation(forum["id"], moderator, "restrict", "user", subject, subject, reason)
            group_follow_drop(forum, subject)
    else:
        return
    if item_kind:
        if federation_store(forum, item_kind, item["id"], object, actor, activity):
            group_announce(forum, activity)
    elif federation_store(forum, "user", "", "", actor, activity):
        group_announce(forum, activity)

def group_received_flag(forum, actor, activity):
    """A report of a post or comment from another server, for the moderators:
    taken as a member's is, from one who may view the forum and is under no
    ban, through report_take. It names at most REPORT_ITEMS items, and the
    people of one server who are not members file at most
    REPORT_SERVER_LIMIT reports in the hour between them."""
    if not group_allowed(forum, actor, "view"):
        return
    details = cap_text(str(activity.get("summary", "") or activity.get("content", "") or ""))
    stranger = not group_member_of(forum["id"], actor)
    servers = "%://" + host_of(actor) + "/%"
    name = None
    for object in listed(activity.get("object"))[:development("reports/items", REPORT_ITEMS)]:
        kind, item = group_item_of(forum, object_id(object))
        if not kind:
            continue
        if stranger:
            filed = mochi.db.row("select count(*) as count from reports where forum=? and reporter like ? and created>?", forum["id"], servers, mochi.time.now() - 3600)
            if filed and filed["count"] >= development("reports/server", REPORT_SERVER_LIMIT):
                return
        if name == None:
            name = group_person(actor)
        report_take(forum, actor, kind, item["id"], "other", details, name)

def function_activitypub_object(context, account, id):
    """A post or comment a member here published to a community as their own
    account, as it stands now: core serves it at its id and lists its Create,
    which a server told of the group's Announce fetches before it takes the
    object. None where it is gone, removed or the forum no longer published."""
    post = mochi.db.row("select * from posts where remote=? and claim=''", id)
    if post:
        forum = get_forum(post["forum"])
        if not forum or not forum.get("address") or post.get("status") == "removed":
            return None
        page = group_object(forum, "Page", post["body"], title=post["title"], link=post.get("url", ""), sensitive=post.get("sensitive", 0), language=post.get("language", ""))
        page["mochi:post"] = post["id"]
        if not is_joined(forum):
            address = group_post_page(forum, post["id"])
            if address:
                page["url"] = address
            page["mochi:member"] = member_digest(post["member"], post["id"])
        return page
    comment = mochi.db.row("select * from comments where remote=? and claim=''", id)
    if comment:
        forum = get_forum(comment["forum"])
        if not forum or not forum.get("address") or comment.get("status") == "removed":
            return None
        parent = mochi.db.row("select remote from comments where id=?", comment["parent"]) if comment.get("parent") else mochi.db.row("select remote from posts where id=?", comment["post"])
        note = group_object(forum, "Note", comment["body"], parent=parent["remote"] if parent and parent.get("remote") else "")
        note["mochi:comment"] = comment["id"]
        if not is_joined(forum):
            note["mochi:member"] = member_digest(comment["member"], comment["id"])
        return note
    return None

def function_activitypub_featured(context, account):
    """The records of the pinned posts of the forum published as this group."""
    forum = mochi.db.row("select id from forums where hosted=?", account)
    if not forum:
        return []
    return [row["remote"] for row in mochi.db.rows("select remote from posts where forum=? and pinned>0 and status='approved' and remote!='' order by updated desc", forum["id"])]

# === Communities joined as the user's own account (the federation plan, phase 21) ===
#
# A community on Lemmy, Mbin, PieFed or another Mochi server is joined by its
# !name@host: one of the user's hosted fediverse accounts follows the Group,
# and the community becomes a forums row keyed by the group's id, as phase
# 14's are, with the account it was joined through and the group's address
# set and no server-side id. What the group announces fills it; what the user
# writes goes out from the account addressed to the group, which vouches for
# it to everyone else. The phase 14 functions dispatch here where the row is
# a joined one, so the actions above branch once on is_community.

JOIN_LANGUAGE = 16
JOIN_PAGE = 50

def joined_schema_create():
    """The columns of phase 21, at creation and by the migration alike: a
    post's sensitive mark and language, both carried on its Page, and a
    forum's sensitive mark, carried on its Group."""
    def add(table, column, ddl):
        if not any([c["name"] == column for c in mochi.db.table(table)]):
            mochi.db.execute("alter table " + table + " add column " + column + " " + ddl)
    add("posts", "sensitive", "integer not null default 0")
    add("posts", "language", "text not null default ''")
    add("forums", "sensitive", "integer not null default 0")

def handle_schema_create():
    """A community's handle, name@host, at creation and by the migration
    alike."""
    if not any([c["name"] == "handle" for c in mochi.db.table("forums")]):
        mochi.db.execute("alter table forums add column handle text not null default ''")

def is_joined(forum):
    """A community joined as one of the user's own hosted accounts, as
    against one read through a linked account: its address is set and it is
    not a forum of ours published as a group."""
    return bool(forum and forum.get("account") and forum.get("address") and not forum.get("hosted"))

def hosted_accounts():
    """The user's hosted fediverse accounts, which communities are joined with."""
    return [acc for acc in (mochi.account.list("network") or []) if acc.get("hosted") and acc.get("type") == "fediverse" and acc.get("url")]

def joined_account(forum):
    """The hosted account a joined community is read and written through, or
    None where the community is not joined or the account is gone."""
    if not is_joined(forum):
        return None
    acc = mochi.account.get(forum["account"])
    return acc if acc and acc.get("hosted") and acc.get("type") == "fediverse" and acc.get("url") else None

def joined_user(forum):
    """The member who holds a joined community, as (id, name): its one
    members row."""
    row = mochi.db.row("select id, name from members where forum=?", forum["id"])
    return (row["id"], row["name"]) if row else ("", "")

def listed(value):
    """A JSON array as core hands it to Starlark - a tuple - or a list, as a
    list; a single value as a list of one; nothing for None."""
    if value == None:
        return []
    if type(value) in ("list", "tuple"):
        return list(value)
    return [value]

# === Marks on a post ===

def language_tag(value):
    """A language tag as a post carries it: letters, digits and hyphens
    within length, lowercased; '' for none."""
    value = str(value or "").strip().lower()
    if not value or len(value) > JOIN_LANGUAGE:
        return ""
    for ch in value.elems():
        if not (ch.isalpha() or ch.isdigit() or ch == "-"):
            return ""
    return value

def marks_content(e, before=None):
    """(sensitive, language) as an event carries them; an event silent on
    one keeps the row's, where a row is given."""
    sensitive = e.content("sensitive")
    if sensitive == None:
        sensitive = (before or {}).get("sensitive", 0)
    language = e.content("language")
    if language == None:
        language = (before or {}).get("language", "")
    return (1 if sensitive in (1, True, "1") else 0, language_tag(language))

def post_marks(a):
    """(sensitive, language) as a form names them: None for a field the form
    leaves out, which an edit reads as unchanged; an empty language field
    clears the language."""
    sensitive = a.input("sensitive")
    if sensitive != None:
        sensitive = 1 if str(sensitive).lower() in ("1", "true", "on") else 0
    language = a.input("language")
    if language == None and len(a.inputs("language")) > 0:
        language = ""
    if language != None:
        language = language_tag(language)
    return (sensitive, language)

def object_marks(object):
    """(sensitive, language) as a Page or Note carries them: the sensitive
    mark, and the tag of its language entry as Lemmy names it, else the first
    key of its contentMap as Mastodon does."""
    sensitive = 1 if object.get("sensitive") == True else 0
    language = ""
    entry = object.get("language")
    if type(entry) == "dict":
        language = language_tag(entry.get("identifier"))
    if not language and type(object.get("contentMap")) == "dict":
        for key in object["contentMap"]:
            language = language_tag(key)
            break
    return (sensitive, language)

def object_mark(object, sensitive, language):
    """Put a post's marks on its Page or Note: sensitive as every network
    reads it, the language as Lemmy names it and as a contentMap Mastodon
    reads."""
    object["sensitive"] = bool(sensitive)
    if language:
        object["language"] = {"identifier": language, "name": language}
        object["contentMap"] = {language: object.get("content", "")}
    return object

def joined_image(object):
    """The image a Page shows, where it names one: its image, else the first
    Image attachment, as Lemmy's image posts carry it."""
    image = object.get("image")
    if type(image) == "dict" and remote_ok(image.get("url")):
        return safe_web_link(str(image["url"]))
    for attachment in listed(object.get("attachment")):
        if type(attachment) == "dict" and attachment.get("type") == "Image" and remote_ok(attachment.get("url")):
            return safe_web_link(str(attachment["url"]))
    return ""

# === Joining and leaving ===

def community_identifier(value):
    """name@host from what a person writes - !name@host, @name@host or
    name@host - or the group's own address, which resolves as it is; '' for
    neither."""
    value = str(value or "").strip()
    if value.startswith("https://") or value.startswith("http://"):
        return value if remote_ok(value) else ""
    value = value.lstrip("!").lstrip("@")
    if "@" not in value or " " in value or "/" in value or len(value) > 256:
        return ""
    return value

def joined_answer(forum, already):
    return {"id": forum["id"], "fingerprint": forum.get("fingerprint") or forum_fingerprint(forum["id"]), "name": forum["name"], "already_subscribed": already}

def community_resolve(address):
    """The Group a community on another server is, from !name@host or its
    address. Answers (found, None) or (None, failure)."""
    identifier = community_identifier(address)
    if not identifier:
        return None, (400, "errors.invalid_community")
    found = mochi.account.resolve(identifier)
    if not found or found.get("network") != "fediverse" or found.get("type") != "group" or not remote_ok(found.get("id", "")):
        return None, (404, "errors.community_not_found")
    return found, None

def joined_name(found):
    return text_cut_plain(str(found.get("name") or found.get("username") or found["id"]).strip(), 200)

def joined_handle(found):
    return community_handle(found.get("username"), found.get("host")) or address_handle(found["id"])

def communities_lookup(address):
    """A community on another server as Find shows it before it is joined:
    the name and handle its forum would have, and its avatar. Answers
    (result, None) or (None, failure)."""
    found, failure = community_resolve(address)
    if failure:
        return None, failure
    return {"id": found["id"], "name": joined_name(found), "handle": joined_handle(found), "avatar": safe_web_link(found.get("avatar", ""))}, None

def action_communities_lookup(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = communities_lookup(a.input("address", ""))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

def communities_join(user_id, user_name, address, account):
    """Join a community on another server as one of the user's hosted
    accounts - account, or the first where it is empty: !name@host or its
    address resolves to a Group, the account follows it and the community
    becomes a forum, filled by what the group announces, its recent posts
    read from its outbox now. Answers (result, None) or (None, failure)."""
    if not community_identifier(address):
        return None, (400, "errors.invalid_community")
    wanted = account or ""
    acc = None
    for candidate in hosted_accounts():
        if not wanted or candidate["id"] == wanted:
            acc = candidate
            break
    if not acc:
        return None, (400, "errors.no_hosted_account")
    found, failure = community_resolve(address)
    if failure:
        return None, failure
    forum = mochi.db.row("select * from forums where id=?", found["id"])
    if forum:
        return joined_answer(forum, True), None
    followed = mochi.account.follow(acc["id"], found["id"])
    forum = joined_row(found, acc, user_id, user_name)
    joined_backfill(forum, acc, found.get("outbox", ""))
    out = joined_answer(forum, False)
    out["accepted"] = bool(followed and followed.get("accepted"))
    return out, None

def action_communities_join(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = communities_join(a.user.identity.id, a.user.identity.name, a.input("address", ""), a.input("account", ""))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

def joined_row(found, acc, user_id, user_name):
    """The forums row of a community just joined: keyed by the group's id,
    named for it, its summary the banner, the account and the address set,
    and the user its one member."""
    now = mochi.time.now()
    name = joined_name(found)
    banner = text_cut_plain(mochi.text.clean(str(found.get("summary", "") or "")), GROUP_SUMMARY)
    handle = joined_handle(found)
    mochi.db.execute("insert into forums ( id, name, members, updated, fingerprint, account, address, banner, sensitive, handle ) values ( ?, ?, 1, ?, ?, ?, ?, ?, ?, ? )",
        found["id"], name, now, forum_fingerprint(found["id"]), acc["id"], found["id"], banner, 1 if found.get("sensitive") else 0, handle)
    mochi.db.execute("insert into members ( forum, id, name, subscribed ) values ( ?, ?, ?, ? ) on conflict ( forum, id ) do update set name=excluded.name, subscribed=excluded.subscribed",
        found["id"], user_id, user_name or "", now)
    return mochi.db.row("select * from forums where id=?", found["id"])

def joined_backfill(forum, acc, outbox):
    """The group's recent posts, from the first page of its outbox: each item
    is what the group announced, taken as its announces are."""
    if not remote_ok(outbox):
        return
    page = mochi.account.object.read(acc["id"], outbox)
    if type(page) != "dict":
        return
    items = listed(page.get("orderedItems"))
    if not items and remote_ok(page.get("first")):
        first = mochi.account.object.read(acc["id"], str(page["first"]))
        items = listed(first.get("orderedItems")) if type(first) == "dict" else []
    for item in items[:JOIN_PAGE]:
        if type(item) == "dict":
            joined_take(forum, acc, item.get("object") if item.get("type") == "Announce" else item)

def joined_leave(forum):
    """Leave a joined community: the account unfollows the group and its rows
    go."""
    acc = joined_account(forum)
    if acc:
        mochi.account.unfollow(acc["id"], forum["address"])
    joined_drop(forum)
    return {}, None

def joined_drop(forum):
    # The saved posts first, while the posts they name are there to find them by.
    mochi.db.execute("delete from saved where post in (select id from posts where forum=?)", forum["id"])
    forum_drop(forum["id"])

# === Blocks ===

def blocks_add(target):
    """Block a person by their id, a community by its address or a server by
    its domain, for every account of the user's; a joined community blocked
    is left. Answers (result, None) or (None, failure)."""
    target = (target or "").strip()
    if not target or len(target) > GROUP_REMOTE or " " in target:
        return None, (400, "errors.invalid_block")
    forum = mochi.db.row("select * from forums where id=?", target)
    if forum and is_joined(forum):
        joined_drop(forum)
    elif forum and is_community(forum):
        # A community read through a linked account is blocked on its server
        # too, so the account's timeline no longer brings it back.
        acc = community_account(forum)
        if acc and forum.get("community"):
            lemmy_send(acc, "community/block", {"community_id": int(forum["community"]), "block": True})
        joined_drop(forum)
    mochi.account.block.add(target)
    return {}, None

def action_blocks_add(a):
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    result, failure = blocks_add(a.input("target", ""))
    if failure:
        fail(a, failure)
        return
    return {"data": result}

def blocked_set():
    """What the user has blocked, from core: people by their id and servers
    by their domain."""
    actors, domains = {}, {}
    for row in mochi.account.block.list() or []:
        if row.get("actor"):
            actors[row["actor"]] = True
        elif row.get("domain"):
            domains[str(row["domain"]).lower()] = True
    return (actors, domains)

def blocked_author(blocked, member):
    """Whether an author on another network is blocked: by their id, or by
    their server or one above it."""
    member = str(member or "")
    if not member.startswith("http"):
        return False
    if member in blocked[0]:
        return True
    host = host_of(member)
    for domain in blocked[1]:
        if host == domain or host.endswith("." + domain):
            return True
    return False

def unblocked(a, items):
    """The items whose authors the caller has not blocked; nothing is read from
    core while no author is on another network. Blocks are the caller's own:
    an anonymous caller has none, and core answers the list to a signed-in
    user alone."""
    if not a.user:
        return list(items)
    blocked = None
    out = []
    for item in items:
        if str(item.get("member", "")).startswith("http"):
            if blocked == None:
                blocked = blocked_set()
            if blocked_author(blocked, item["member"]):
                continue
        out.append(item)
    return out

# === Cross-posts ===

def crossposts(post):
    """The other posts here carrying the same link, each in its forum."""
    url = post.get("url", "")
    if not url:
        return []
    out = []
    for row in mochi.db.rows("select p.id, p.title, p.forum, f.name, f.handle from posts p join forums f on f.id=p.forum where p.url=? and p.id!=? and p.status='approved' order by p.created desc limit 20", url, post["id"]) or []:
        out.append({"post": row["id"], "title": row["title"], "forum": row["forum"], "forum_name": row["name"], "handle": row["handle"], "fingerprint": forum_fingerprint(row["forum"])})
    return out

# === A forum's sensitive mark ===

def action_sensitive_set(a):
    """Mark the forum sensitive, or not: its group says so, and the members
    are told."""
    if not a.user:
        a.error.label(401, "errors.not_logged_in")
        return
    forum = get_forum(a.input("forum"))
    if not forum:
        a.error.label(404, "errors.forum_not_found")
        return
    if not owned(forum["id"]) or not check_access(a, forum["id"], "manage"):
        a.error.label(403, "errors.not_forum_owner")
        return
    sensitive = 1 if str(a.input("sensitive", "") or "").lower() in ("1", "true", "on") else 0
    mochi.db.execute("update forums set sensitive=?, updated=? where id=?", sensitive, mochi.time.now(), forum["id"])
    group_refresh(forum["id"])
    broadcast_event(forum["id"], "update", {"sensitive": sensitive})
    return {"data": {"sensitive": sensitive}}

# === What the user writes, from their account ===

def community_image_type(data):
    """The raster image type bytes carry in their own signature, which an
    image is uploaded through an account as and its copy then served under;
    "" for bytes that carry none, the browser's declared type counting for
    nothing. An SVG, which can carry script, is not a raster image."""
    if data == None:
        return ""
    sniffed = attachment_sniff(data)
    if sniffed.startswith("image/") and sniffed != "image/svg+xml":
        return sniffed
    return ""

def community_image_head(att):
    """The start of a stored file, all community_image_type reads."""
    file = attachment_filename(att["id"], att["name"])
    if hasattr(mochi.file, "head"):
        return mochi.file.head(file, attachment_sniff_length)
    return mochi.file.read(file, attachment_sniff_maximum)

def community_uploads(acc, save):
    """The images save(object) keeps for a post or comment in a community,
    uploaded through the account and answered as (url, caption) each; the
    local copies go either way. A community post or comment carries only
    images, and nothing goes out without one the user added: a file whose own
    bytes are not a raster image (community_image_type) refuses the lot
    before any uploads, and the first image that fails to upload stops the
    rest and answers why. Answers (images, None) or (None, failure)."""
    stored = save("upload/" + mochi.uid())
    failure = None
    for att in stored:
        if not community_image_type(community_image_head(att)):
            failure = (400, "errors.upload_image_only", {"name": att["name"]})
            break
    images = []
    for att in stored:
        if not failure:
            data = mochi.file.read(attachment_filename(att["id"], att["name"]), mochi.file.maximum())
            kind = community_image_type(data)
            uploaded = mochi.account.upload(acc["id"], data, kind, name=att["name"], description=att.get("caption", "")) if data != None and kind else None
            failure = upload_refusal(acc, att, uploaded)
            if not failure:
                images.append((uploaded["url"], att.get("caption", "") or att["name"]))
        attachment_delete(att["id"])  # attachment-ok: the local copies save just stored under a fresh object, removed once uploaded
    if failure:
        return None, failure
    return images, None

def upload_refusal(acc, att, uploaded):
    """Why a file did not upload through the account, as the action's failure
    naming it, with the reason core gives in the user's language
    (mochi.account.upload); None where it uploaded."""
    if uploaded and safe_web_link(uploaded.get("url", "")):
        return None
    failed = uploaded.get("error") if uploaded and type(uploaded.get("error")) == "dict" else {}
    status = 403 if failed.get("reason") == "blocked" else 502
    if failed.get("message"):
        return (status, "errors.upload_failed_because", {"name": att["name"], "reason": str(failed["message"])})
    return (status, "errors.upload_failed", {"name": att["name"]})

def community_edit_images(acc, post, body, link, save):
    """An edit's added images, uploaded through the account: the first is the
    link where the post has none, the rest go into the body. link is None
    where the edit leaves it, and stays so unless an image becomes it.
    Answers (body, link, None) or (body, link, failure)."""
    images, failure = community_uploads(acc, save)
    if failure:
        return (body, link, failure)
    if images:
        current = link if link != None else (post.get("url", "") or "")
        body, chosen = community_images(body, current, images)
        if chosen != current:
            link = chosen
    return (body, link, None)

def community_images(body, link, images):
    """A post's images as a community shows them: the first becomes the
    post's link where it has none, the rest go into the body as markdown.
    Answers (body, link)."""
    if not link and images:
        link = images[0][0]
        images = images[1:]
    if images:
        body = (body or "") + "\n\n" + "\n\n".join(["![" + alt.replace("]", "") + "](" + u + ")" for u, alt in images])
    return (body, link)

def joined_post_create(forum, user_id, user_name, title, body, link, sensitive, language, save, id):
    """A post into a joined community: published from the account as a Page
    addressed to the group, and kept here under id as the user's own. The row
    is written before the account publishes, which names the post by it. A
    resend can come at once, while the publish is still under way (a client
    sends again as soon as its connection drops), and is told to wait
    (creating); a publish that fails deletes the row, so a resend after it
    makes the post afresh."""
    acc = joined_account(forum)
    if not acc or not acc.get("enabled", 1):
        return None, (403, "errors.account_not_linked")
    images, failure = community_uploads(acc, save)
    if failure:
        return None, failure
    body, link = community_images(body, link, images)
    if not mochi.text.valid(body, "text"):
        return None, (400, "errors.invalid_body")
    post_id = id
    now = mochi.time.now()
    card = link_card(link)
    mochi.db.execute("insert into posts ( id, forum, member, name, title, body, status, created, updated, url, thumbnail, embed, sensitive, language ) values ( ?, ?, ?, ?, ?, ?, 'approved', ?, ?, ?, ?, ?, ?, ? )",
        post_id, forum["id"], user_id, user_name, title, body, now, now, card[0], card[1], card[2], sensitive, language)
    page = group_object(forum, "Page", body, title=title, link=card[0], sensitive=sensitive, language=language)
    page["mochi:post"] = post_id
    result = mochi.account.object.create(acc["id"], page, key="forum|" + post_id)
    if not result or not result.get("id"):
        mochi.db.execute("delete from posts where id=?", post_id)
        return None, (502, "errors.community_unavailable")
    mochi.db.execute("update posts set remote=? where id=?", str(result["id"]), post_id)
    mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
    mochi.db.commit.fire("posts", "insert", post_id)
    follow(forum["id"], post_id)
    return {"id": post_id, "forum": forum["id"]}, None

def joined_post_edit(forum, post, user_id, title, body, link, sensitive, language, save):
    """The user's edit of their own post in a joined community: the record is
    updated from the account, and the row here, with any images it adds.
    sensitive and language are None where the edit leaves them."""
    acc = joined_account(forum)
    if not acc or not post.get("remote") or post["member"] != user_id:
        return None, (403, "errors.not_allowed_to_edit_this_post")
    body, link, failure = community_edit_images(acc, post, body, link, save)
    if failure:
        return None, failure
    sensitive = post.get("sensitive", 0) if sensitive == None else sensitive
    language = post.get("language", "") if language == None else language
    now = mochi.time.now()
    card = link_card(link) if link != None and link != post.get("url", "") else (post.get("url", ""), post.get("thumbnail", ""), post.get("embed", ""))
    mochi.db.execute("update posts set title=?, body=?, url=?, thumbnail=?, embed=?, sensitive=?, language=?, updated=?, edited=? where id=?",
        title, body, card[0], card[1], card[2], sensitive, language, now, now, post["id"])
    page = group_object(forum, "Page", body, title=title, link=card[0], sensitive=sensitive, language=language)
    page["mochi:post"] = post["id"]
    mochi.account.object.update(acc["id"], post["remote"], page)
    mochi.db.commit.fire("posts", "update", post["id"])
    return {"id": post["id"], "forum": forum["id"]}, None

def joined_post_delete(forum, post, user_id):
    acc = joined_account(forum)
    if not acc or post["member"] != user_id:
        return None, (403, "errors.not_allowed_to_delete_this_post")
    if post.get("remote"):
        mochi.account.object.delete(acc["id"], post["remote"])
    post_purge(forum["id"], post["id"], user_id)
    return {"forum": forum["id"]}, None

def joined_comment_create(forum, post_id, parent_id, user_id, user_name, body, save, id):
    """A comment in a joined community: a Note from the account in reply to
    the post's or the parent's record, kept here under id as the user's own.
    The row comes before the publish, as in joined_post_create: a resend
    while the publish is under way is told to wait, and a publish that fails
    deletes the row."""
    acc = joined_account(forum)
    if not acc or not acc.get("enabled", 1):
        return None, (403, "errors.account_not_linked")
    post = mochi.db.row("select * from posts where id=? and forum=?", post_id, forum["id"])
    if not post or not post.get("remote"):
        return None, (404, "errors.post_not_found")
    if post.get("locked"):
        return None, (403, "errors.this_post_is_locked")
    parent = post["remote"]
    if parent_id:
        above = mochi.db.row("select remote from comments where id=? and post=?", parent_id, post_id)
        if not above or not above.get("remote"):
            return None, (404, "errors.parent_comment_not_found")
        parent = above["remote"]
    images, failure = community_uploads(acc, save)
    if failure:
        return None, failure
    if images:
        body = (body or "") + "\n\n" + "\n\n".join(["![" + alt.replace("]", "") + "](" + u + ")" for u, alt in images])
    comment_id = id
    now = mochi.time.now()
    mochi.db.execute("insert into comments ( id, forum, post, parent, member, name, body, status, created ) values ( ?, ?, ?, ?, ?, ?, ?, 'approved', ? )",
        comment_id, forum["id"], post_id, parent_id or "", user_id, user_name, body, now)
    note = group_object(forum, "Note", body, parent=parent)
    note["mochi:comment"] = comment_id
    result = mochi.account.object.create(acc["id"], note, key="comment|" + comment_id)
    if not result or not result.get("id"):
        mochi.db.execute("delete from comments where id=?", comment_id)
        return None, (502, "errors.community_unavailable")
    mochi.db.execute("update comments set remote=? where id=?", str(result["id"]), comment_id)
    mochi.db.execute("update posts set updated=? where id=?", now, post_id)
    recount_post_comments(post_id)
    mochi.db.commit.fire("comments", "insert", comment_id)
    follow(forum["id"], post_id)
    return {"id": comment_id, "forum": forum["id"], "post": post_id}, None

def joined_comment_edit(forum, comment, user_id, body):
    acc = joined_account(forum)
    if not acc or not comment.get("remote") or comment["member"] != user_id:
        return None, (403, "errors.not_allowed_to_edit_this_comment")
    parent =mochi.db.row("select remote from comments where id=?", comment["parent"]) if comment.get("parent") else mochi.db.row("select remote from posts where id=?", comment["post"])
    now = mochi.time.now()
    mochi.db.execute("update comments set body=?, edited=? where id=?", body, now, comment["id"])
    note = group_object(forum, "Note", body, parent=parent["remote"] if parent and parent.get("remote") else "")
    note["mochi:comment"] = comment["id"]
    mochi.account.object.update(acc["id"], comment["remote"], note)
    mochi.db.commit.fire("comments", "update", comment["id"])
    return {"forum": forum["id"], "post": comment["post"], "comment": comment["id"]}, None

def joined_comment_delete(forum, comment, user_id):
    acc = joined_account(forum)
    if not acc or comment["member"] != user_id:
        return None, (403, "errors.not_allowed_to_delete_this_comment")
    if comment.get("remote"):
        mochi.account.object.delete(acc["id"], comment["remote"])
    comment_purge(forum["id"], comment, user_id)
    return {"forum": forum["id"], "post": comment["post"]}, None

def joined_vote(forum, post, comment, user_id, vote):
    """A vote in a joined community: cast here, and carried to the group as
    a Like or Dislike from the account, the one before undone first."""
    acc = joined_account(forum)
    if not acc or not acc.get("enabled", 1):
        return None, (403, "errors.not_allowed_to_vote")
    kind = "comment" if comment else "post"
    item = comment or post
    if not item.get("remote"):
        return None, (404, "errors." + kind + "_not_found")
    before =group_vote_remote(kind, item["id"], user_id)
    if vote == "":
        if comment:
            mochi.db.execute("delete from votes where comment=? and voter=?", comment["id"], user_id)
        else:
            mochi.db.execute("delete from votes where post=? and comment='' and voter=?", post["id"], user_id)
    else:
        mochi.db.execute("insert into votes ( forum, post, comment, voter, vote ) values ( ?, ?, ?, ?, ? ) on conflict ( forum, post, comment, voter ) do update set vote=excluded.vote",
            forum["id"], post["id"], comment["id"] if comment else "", user_id, vote)
    if comment:
        recount_comment_votes(comment["id"])
        mochi.db.commit.fire("comments", "update", comment["id"])
    else:
        recount_post_votes(post["id"])
        mochi.db.execute("update posts set updated=? where id=?", mochi.time.now(), post["id"])
        mochi.db.commit.fire("posts", "update", post["id"])
        if vote:
            update_interests_from_vote(post["id"], vote == "up")
    group_publish_vote(forum, user_id, kind, item["id"], item["remote"], vote, before, account=acc)
    out = {"forum": forum["id"], "post": post["id"]}
    if comment:
        out["comment"] = comment["id"]
    return out, None

# === What the group announces to the account ===

def joined_forums(account):
    """The communities joined through an account, by the group's id."""
    return {row["id"]: row for row in mochi.db.rows("select * from forums where account=? and address!='' and hosted=''", account) or []}

def joined_receive(account, activities):
    """What the communities a hosted account has joined send it: each group's
    announces of what it accepted, and the copy a server sends the author of
    a post or comment replied to directly, addressed to the community."""
    forums = joined_forums(account)
    if not forums:
        return
    acc = mochi.account.get(account)
    if not acc or not acc.get("url"):
        return
    for item in activities or []:
        if type(item) != "dict":
            continue
        actor = str(item.get("actor", "") or "")
        kind = str(item.get("type", "") or "")
        activity = item.get("activity")
        if type(activity) != "dict" or not remote_ok(actor) or host_of(actor) != host_of(object_id(activity.get("id"))):
            continue
        if kind == "Announce":
            forum = forums.get(actor)
            if forum:
                joined_take(forum, acc, activity.get("object"))
        elif kind in ("Create", "Update", "Delete", "Like", "Dislike", "Undo"):
            forum = joined_addressed(forums, activity)
            if forum:
                joined_activity(forum, acc, actor, activity, announced=False)

def authored_receive(account, activities):
    """A vote a server sends the author of a post or comment rather than its
    community, as Mastodon and NodeBB do: a Like or a Dislike of what the
    account published to a forum the user hosts, or the Undo of one, counted
    as the group counts what it is sent."""
    acc = None
    for item in activities or []:
        if type(item) != "dict":
            continue
        actor = str(item.get("actor", "") or "")
        kind = str(item.get("type", "") or "")
        activity = item.get("activity")
        if type(activity) != "dict" or not remote_ok(actor) or host_of(actor) != host_of(object_id(activity.get("id"))):
            continue
        voted = activity
        if kind == "Undo" and type(activity.get("object")) == "dict":
            voted = activity["object"]
        elif kind not in ("Like", "Dislike"):
            continue
        if str(voted.get("type", "") or "") not in ("Like", "Dislike"):
            continue
        remote = object_id(voted.get("object"))
        if not acc:
            acc = mochi.account.get(account)
            if not acc or not acc.get("url"):
                return
        if not remote_ok(remote) or not remote.startswith(acc["url"] + "/"):
            continue
        forum = authored_forum(remote)
        if not forum or not owned(forum["id"]):
            continue
        if kind == "Undo":
            group_received_undo(forum, actor, activity)
        else:
            group_received_vote(forum, actor, activity, "up" if kind == "Like" else "down")

def authored_forum(remote):
    """The hosted forum holding the post or comment of a record, or None."""
    return mochi.db.row("select f.* from forums f join posts p on p.forum=f.id where p.remote=? and p.claim='' and f.hosted!=''", remote) or mochi.db.row("select f.* from forums f join comments c on c.forum=f.id where c.remote=? and c.claim='' and f.hosted!=''", remote)

def joined_addressed(forums, activity):
    """The joined community an activity or its object names as the audience
    or among to and cc, or None."""
    object = activity.get("object") if type(activity.get("object")) == "dict" else {}
    for source in (activity, object):
        for key in ("audience", "to", "cc"):
            for address in listed(source.get(key)):
                if type(address) == "string" and address in forums:
                    return forums[address]
    return None

def joined_take(forum, acc, announced):
    """What a group announced: the activity it accepted, inlined as Lemmy
    does, or named by id and read from its server; or the object itself, as
    Mastodon announces, taken as its author's creation of it."""
    if type(announced) == "string":
        if not remote_ok(announced):
            return
        announced = mochi.account.object.read(acc["id"], announced)
    if type(announced) != "dict":
        return
    kind = str(announced.get("type", "") or "")
    if kind in ("Page", "Article", "Note"):
        author = object_id(announced.get("attributedTo"))
        announced = {"id": object_id(announced.get("id")) + "#create", "type": "Create", "actor": author, "object": announced}
    joined_activity(forum, acc, object_id(announced.get("actor")), announced)

def joined_activity(forum, acc, actor, activity, announced=True):
    """One activity for a joined community, by its kind; the account's own,
    echoed back, are already here. announced is whether the group vouched for
    it; one sent straight to the account, naming the community in fields its
    sender writes, carries its actor's own word alone (joined_direct)."""
    if not remote_ok(actor):
        return
    if not announced and not joined_direct(forum, acc, actor, activity):
        return
    kind = str(activity.get("type", "") or "")
    object = activity.get("object")
    if kind == "Create" and type(object) == "dict":
        joined_created(forum, acc, actor, object)
    elif actor == acc["url"]:
        return
    elif kind == "Update" and type(object) == "dict":
        joined_updated(forum, actor, object)
    elif kind == "Delete":
        joined_deleted(forum, actor, activity)
    elif kind in ("Like", "Dislike"):
        joined_voted(forum, actor, object_id(object), "up" if kind == "Like" else "down")
    elif kind == "Undo" and type(object) == "dict":
        inner = str(object.get("type", "") or "")
        if inner in ("Like", "Dislike"):
            joined_voted(forum, actor, object_id(object.get("object")), "")
        elif inner == "Lock":
            joined_locked(forum, object_id(object.get("object")), 0)
        elif inner == "Delete":
            joined_restored(forum, object_id(object.get("object")))
    elif kind == "Lock":
        joined_locked(forum, object_id(object), 1)
    elif kind in ("Add", "Remove") and str(activity.get("target", "") or "").endswith("/featured"):
        joined_pinned(forum, object_id(object), 1 if kind == "Add" else 0)

def joined_direct(forum, acc, actor, activity):
    """Whether an activity sent straight to the account, not announced by the
    group, is one its actor may make on their own word: a reply to the
    account's own post or comment, which a server sends the author as well as
    the community; their edit or deletion of their own post or comment; their
    own vote or its undoing. Not a post, a removal of another's, a lock, or the
    undoing of a removal or lock: those are the community's to make, and only
    its Announce carries them."""
    kind = str(activity.get("type", "") or "")
    object = activity.get("object")
    if kind == "Create":
        if type(object) != "dict" or str(object.get("type", "") or "") != "Note":
            return False
        above, item = group_item_of(forum, object_id(object.get("inReplyTo")))
        return above != None and item["member"] == joined_user(forum)[0]
    if kind == "Update":
        return type(object) == "dict"
    if kind == "Delete":
        above, item = group_item_of(forum, object_id(object))
        return above != None and item["member"] == actor
    if kind in ("Like", "Dislike"):
        return True
    if kind == "Undo" and type(object) == "dict":
        return str(object.get("type", "") or "") in ("Like", "Dislike")
    return False

def joined_created(forum, acc, actor, object):
    """A Page becomes a post and a Note a comment under what its inReplyTo
    names, each by its author's identifier; the account's own, where it is
    not here already, as the user's."""
    remote = object_id(object.get("id"))
    kind = str(object.get("type", "") or "")
    if not remote_ok(remote) or host_of(remote) != host_of(actor) or object_id(object.get("attributedTo")) not in ("", actor):
        return
    own = actor == acc["url"]
    if own:
        member, name = joined_user(forum)
        if not member:
            return
    else:
        member, name = actor, group_person(actor)
    created = mochi.time.parse(str(object.get("published", "") or "")) or mochi.time.now()
    now = mochi.time.now()
    if kind in ("Page", "Article"):
        if mochi.db.exists("select 1 from posts where remote=?", remote):
            return
        body = group_text(object)
        if not mochi.text.valid(body, "text"):
            body = ""
        title = text_cut_plain(str(object.get("name", "") or "").strip(), 1000)
        if not mochi.text.valid(title, "name"):
            title = text_cut_plain(body.strip().split("\n")[0], 200)
            if not mochi.text.valid(title, "name"):
                return
        link = group_link(object) or joined_image(object)
        card = link_card(link) if link else ("", "", "")
        if not card[1]:
            card = (card[0], joined_image(object) if card[0] != joined_image(object) else "", card[2])
        sensitive, language = object_marks(object)
        # A Mochi member's record names its post's id, so the post is the same
        # item on every server that holds it.
        post_id = group_named_id(object.get("mochi:post"))
        mochi.db.execute("insert into posts ( id, forum, member, name, title, body, status, created, updated, url, thumbnail, embed, remote, sensitive, language ) values ( ?, ?, ?, ?, ?, ?, 'approved', ?, ?, ?, ?, ?, ?, ?, ? )",
            post_id, forum["id"], member, name, title, body, created, created, card[0], card[1], card[2], remote, sensitive, language)
        if created > (forum.get("updated") or 0):
            mochi.db.execute("update forums set updated=? where id=?", created, forum["id"])
        mochi.db.commit.fire("posts", "insert", post_id)
    elif kind == "Note":
        if mochi.db.exists("select 1 from comments where remote=?", remote):
            return
        parent_remote = object_id(object.get("inReplyTo"))
        post = mochi.db.row("select * from posts where forum=? and remote=?", forum["id"], parent_remote) if parent_remote else None
        parent_id = ""
        if not post:
            parent = mochi.db.row("select * from comments where forum=? and remote=?", forum["id"], parent_remote) if parent_remote else None
            if not parent:
                return
            parent_id = parent["id"]
            post = mochi.db.row("select * from posts where forum=? and id=?", forum["id"], parent["post"])
            if not post:
                return
        body = group_text(object)
        if not mochi.text.valid(body, "text"):
            return
        comment_id = group_named_id(object.get("mochi:comment"))
        mochi.db.execute("insert into comments ( id, forum, post, parent, member, name, body, status, created, remote ) values ( ?, ?, ?, ?, ?, ?, ?, 'approved', ?, ? )",
            comment_id, forum["id"], post["id"], parent_id, member, name, body, created, remote)
        mochi.db.execute("update posts set updated=? where id=?", now, post["id"])
        recount_post_comments(post["id"])
        mochi.db.execute("update forums set updated=? where id=?", now, forum["id"])
        mochi.db.commit.fire("comments", "insert", comment_id)
        if not own:
            notify_activity(forum, joined_user(forum)[0], post, {"id": comment_id, "parent": parent_id, "member": member, "name": name, "body": body})

def joined_updated(forum, actor, object):
    """An author's edit of their own post or comment."""
    remote = object_id(object.get("id"))
    kind, item = group_item_of(forum, remote)
    if not kind or item["member"] != actor:
        return
    body = group_text(object)
    if not mochi.text.valid(body, "text"):
        return
    now = mochi.time.now()
    if kind == "post":
        title = text_cut_plain(str(object.get("name", "") or item["title"]).strip(), 1000)
        if not mochi.text.valid(title, "name"):
            return
        sensitive, language = object_marks(object)
        mochi.db.execute("update posts set title=?, body=?, sensitive=?, language=?, updated=?, edited=? where id=?", title, body, sensitive, language, now, now, item["id"])
        link = group_link(object) or joined_image(object)
        if link != (item.get("url") or ""):
            post_link_apply(item["id"], link)
        mochi.db.commit.fire("posts", "update", item["id"])
    else:
        mochi.db.execute("update comments set body=?, edited=? where id=?", body, now, item["id"])
        mochi.db.commit.fire("comments", "update", item["id"])

def joined_deleted(forum, actor, activity):
    """An author's deletion of their post or comment, or a moderator's
    removal of another's, the group having vouched for either."""
    remote = object_id(activity.get("object"))
    kind, item = group_item_of(forum, remote)
    if not kind:
        return
    if item["member"] == actor:
        joined_item_delete(forum, kind, item)
    elif item.get("status") != "removed":
        reason = str(activity.get("summary", "") or "")
        if kind == "post":
            post_status_set(forum["id"], item, "removed", actor, reason, actor)
        else:
            comment_status_set(forum["id"], item, "removed", actor, reason, actor)

def joined_item_delete(forum, kind, item):
    """An author's deletion of their own post or comment: a comment's replies
    go with it, as in a forum here."""
    if kind == "post":
        post_purge(forum["id"], item["id"])
    else:
        comment_purge(forum["id"], item)

def joined_restored(forum, remote):
    kind, item = group_item_of(forum, remote)
    if not kind or item.get("status") != "removed":
        return
    if kind == "post":
        post_status_set(forum["id"], item, "approved")
    else:
        comment_status_set(forum["id"], item, "approved")
    mochi.db.commit.fire("posts" if kind == "post" else "comments", "update", item["id"])

def joined_voted(forum, voter, remote, vote):
    """A person's Like or Dislike of a record, or its undoing, counted by
    their identifier."""
    kind, item = group_item_of(forum, remote)
    if not kind:
        return
    if kind == "post":
        if vote:
            mochi.db.execute("replace into votes ( forum, post, comment, voter, vote ) values ( ?, ?, '', ?, ? )", forum["id"], item["id"], voter, vote)
        else:
            mochi.db.execute("delete from votes where post=? and comment='' and voter=?", item["id"], voter)
        recount_post_votes(item["id"])
        mochi.db.commit.fire("posts", "update", item["id"])
        broadcast_websocket(forum["id"], {"type": "post/update", "forum": forum["id"], "post": item["id"], "sender": voter})
    else:
        if vote:
            mochi.db.execute("replace into votes ( forum, post, comment, voter, vote ) values ( ?, ?, ?, ?, ? )", forum["id"], item["post"], item["id"], voter, vote)
        else:
            mochi.db.execute("delete from votes where comment=? and voter=?", item["id"], voter)
        recount_comment_votes(item["id"])
        mochi.db.commit.fire("comments", "update", item["id"])
        broadcast_websocket(forum["id"], {"type": "comment/update", "forum": forum["id"], "post": item["post"], "comment": item["id"], "sender": voter})

def joined_locked(forum, remote, locked):
    kind, item = group_item_of(forum, remote)
    if kind != "post" or bool(item.get("locked")) == bool(locked):
        return
    mochi.db.execute("update posts set locked=?, updated=? where id=?", locked, mochi.time.now(), item["id"])
    broadcast_websocket(forum["id"], {"type": "post/lock", "forum": forum["id"], "post": item["id"], "locked": bool(locked)})

def joined_pinned(forum, remote, pinned):
    kind, item = group_item_of(forum, remote)
    if kind != "post" or bool(item.get("pinned")) == bool(pinned):
        return
    mochi.db.execute("update posts set pinned=? where id=?", pinned, item["id"])
    broadcast_websocket(forum["id"], {"type": "post/pin", "forum": forum["id"], "post": item["id"], "pinned": bool(pinned)})
