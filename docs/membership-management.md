# Membership review and profile management

New approvals create a linked draft when the application has no profile. This
requires the [approval migration](../supabase/migrations/20261216204447_approval_profile_draft.sql)
before the updated council workflow goes live. The migration does not backfill
prior approvals or send historical notifications.

The public application currently accepts individuals only. Existing organization
applications, profiles and affiliations remain available to stewards. Email is
required. The optional `preferred-contact` answer and earlier Telegram handles
stay with the private application.

The [membership documents](../membership.html) are a static copy of the Regen
Commons shared drive agreement and contribution protocol (version 1.0, May 5,
2026), with a guide adapted from the draft onboarding form (0.2, May 2026).
Update that page when the source documents change.

## Independent decisions

The user confirmed that one active steward may approve, decline, request changes,
or reopen an application with a recorded reason. Each command requires the current
steward role, a live Auth session, a request identity, and the expected record revision.

| Area                | States                                                                 | Effect                                                           |
| ------------------- | ---------------------------------------------------------------------- | ---------------------------------------------------------------- |
| Application review  | pending, changes_requested, approved, declined; legacy_active retained | Records a decision on the private submission                     |
| Membership standing | unconfirmed, active, paused, ended                                     | Records the steward's explicit assessment of membership standing |
| Profile visibility  | draft, published, hidden                                               | Controls public website visibility                               |

Approval records the decision, creates and links a missing draft, and queues
one decision email in a single transaction. It keeps an existing profile intact.
Approval leaves standing, publication, submitted consent and access unchanged.
Reopening an application keeps its profile link.
The separate [decision-email feature](membership-decision-emails.md) adds explicit
applicant notifications while preserving these state boundaries.
Standing and visibility are also independent: pausing membership does not hide an
already published profile. The UI describes each operation before its save action.
Standing can be maintained for manually curated members without an application;
it is not inferred from an application or a website visibility label.

Pending applications can be approved, declined, or marked changes_requested.
Changes_requested can move to approved, declined, or pending. Approved and declined
decisions must be reopened to pending before a different outcome is recorded.
Legacy_active can enter any current review state through an explicit steward
decision. Its source meaning is preserved until then.

Existing profiles start with standing unconfirmed. Their names, source identities,
publication states, affiliations, private applications, and original answers are
unchanged. No historical decisions or audit events are fabricated.

## Curated profiles

Members remain individuals or organizations in the same table. The Members view
links to profile management and supports creating a standalone draft. Application
details also support creating a draft linked to that application, linking an
existing matching-type profile, and clearing a link. A profile link is not a merge.

On an unlinked application, **Possible duplicates** shows same-type profiles
with a matching name, website or email on a linked application. It also shows
other unlinked requests with a matching name or email, excluding declines.
Names ignore case and repeated spaces. Websites ignore the scheme, leading
`www.` and trailing slashes. The council sees which fields matched without
receiving another applicant’s contact details in the list.

Compare the records before deciding. If a profile belongs to the applicant, use
**Link an existing profile** and save the link first. Otherwise confirm that
a separate profile is needed. Both approval and manual draft creation check
the reviewed profile IDs again at save time. If the list changed, reload and
review the new matches. A matching unlinked request alone is advisory. No
match automatically merges records, blocks public intake or sends an email.

For an older approval without a link, choose **Create missing draft** on the
request list. This avoids reopening the application or sending another
decision email.

Both paths prefill name, type, location, HTTP or HTTPS website and recognized
contribution areas. Contact details, free text and consent answers stay private.
Stewards write the public summary and vision separately. A new draft starts with
unconfirmed standing. A repeated request returns the same result.

Editors cover name, location, summary, public vision, website/avatar URLs, focus
areas, contribution areas, and individual-to-organization affiliations. URLs must
use HTTP or HTTPS. This feature does not upload files. Member type is fixed after
creation to preserve identity and existing relationships; reclassification remains
a separate controlled operation.

Editing preserves standing and visibility. Edits to a published profile update its
public fields immediately; the form states that consequence. Public member views,
field projections, attribution rules, and page styling remain unchanged. The public
API's legacy Active label remains a publication compatibility value, not the new
private membership standing.

## Onboarding checklist

In **Members**, filter by an outstanding step or choose **Complete** or
**Incomplete**. Open a member and check **Welcomed**, **Profile reviewed**
or **First contribution made** in any order. Choose **Save checklist**.
To correct a mistake, clear the step and save again. The same checklist
is available under **Manage profile**.

The [automation migration](../supabase/migrations/20261217001115_automatic_onboarding.sql) tracks new
events for each member. It leaves existing dates and past activity alone.

- **Welcomed** requires a delivered approval email for the current application
  revision and recipient. A receipt, a provider accepting a send, a bounce or
  a delivery for a superseded decision does not count. Both orders of the
  delivery webhook and send result are supported.
- **Profile reviewed** is recorded when the council publishes the profile.
  Saving a draft or approving an application alone does not count.
- **First contribution made** is recorded for each credited member when their
  contribution is published in the library or they are added to an already
  published entry. Hidden or draft entries wait for publication.

Dates show when each step was recorded. The private history labels automatic
updates and identifies manual corrections. Hiding a profile or removing a credit
does not undo a milestone. If a steward clears a step, it stays unchecked until
a steward checks it again. Checklist changes never send email or change approval,
standing or visibility.

The [onboarding migration](../supabase/migrations/20261216232557_member_onboarding.sql) adds three
steward-only timestamps. Apply it before deploying the updated API.
The checklist shares the member revision and request history with profile
edits. If another steward changes the record, reload before saving.
After an uncertain save, retry the same request to recover the result.

## Historical approvals

The separate [backfill](../scripts/backfill-approved-profiles.sql) creates
private drafts only for approved, unlinked applications with a recorded
approval for the current revision. It skips prior unlinks, possible matches
to existing profiles and overlapping approvals. Review skipped records in
the council. Running it again leaves linked applications alone.

The repair records creation and linking in a single system-labeled
`profile_linked` review event. It has no signed-in steward, so it does not
attribute a member event to the original reviewer. It leaves standing,
published profiles, submitted answers and notification jobs untouched.

## Persistence and access

The migration adds membership_status, revision, and updated_at to members;
extends review_events with actor, state-transition, resulting-revision and link
evidence; and adds member_events with profile snapshots and state changes.
Private membership_requests retains actor-scoped command results for safe replay.

The exposed membership_command RPC runs as its caller. Its private implementation
checks current role/session before replay or mutation, validates allowlisted fields,
locks the affected row, rejects stale revisions, and records the change and history
in one transaction. It cannot change original answers, source identities, Auth
accounts or steward roles. The decision-email extension queues only the message
for an explicit review outcome. Direct table writes stay denied.
Neither a service-role key nor the public-intake capability is used.

New standing and audit fields have no anonymous grants. Existing published field
projections remain unchanged. Review and member histories paginate through provider
limits. Private forms remain in memory, retain values on write failures, and clear
on sign-out, lost authorization, navigation, or page exit. Uncertain requests retain
their exact command and identity. An uncertain save locks its values until retry
recovers the outcome. A definitive validation failure allows correction. Profile
revision and current affiliation choices are read in one PostgREST statement, so
a stale directory response cannot silently overwrite newer relationship edits.

## Verification and release

Run npm run check, npm test, and npm run smoke. The new membership-access.sql suite
belongs only in a disposable database and rolls back its synthetic records. CI
applies every migration to PostgreSQL 17 and runs it alongside the existing suites.
The owning work-plan entry records executed checks and browser evidence.

The applied
[20261031024410_membership_management.sql](../supabase/migrations/20261031024410_membership_management.sql)
matches the hosted migration history. Post-apply checks preserve the existing
profile/application digests and published counts. Deploy the matching API and
dashboard, then verify independent states and public privacy boundaries with
authorized temporary records. Do not run the broad synthetic Auth/role suites in
production or infer hosted verification from fixtures.
