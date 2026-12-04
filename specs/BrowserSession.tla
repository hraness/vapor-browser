---- MODULE BrowserSession ----
EXTENDS Naturals, FiniteSets

(***************************************************************************
 * Formal TLA+ model of vapor-browser's multi-profile tab & ref-epoch
 * protocol.
 *
 * Models:
 *   - Isolated persistent browser profiles bound immutably to tabs
 *   - Monotonically increasing per-tab DOM/navigation epochs
 *   - Ref-based snapshots (@eN) invalidated by navigation or re-snapshot
 *   - Strict rejection of stale-ref and closed-tab actions
 ***************************************************************************)

CONSTANTS
    Tabs,       \* Finite set of tab identifiers, e.g. {"t1", "t2"}
    Profiles,   \* Finite set of profile names, e.g. {"work", "personal"}
    Refs,       \* Finite set of element refs, e.g. {"e1", "e2"}
    MaxEpoch    \* Upper bound on epoch per tab for finite TLC state space

VARIABLES
    openTabs,           \* Function: subset of Tabs -> Profiles
    tabEpoch,           \* Function: Tabs -> 0..MaxEpoch
    tabRefs,            \* Function: Tabs -> SUBSET Refs
    closedTabs,         \* Subset of Tabs that have been closed
    lastActionResult    \* Result record of the most recent ActOnRef (or "none")

vars == <<openTabs, tabEpoch, tabRefs, closedTabs, lastActionResult>>

NoneResult == [kind |-> "none"]

ActionResults ==
    {NoneResult}
    \cup [kind : {"ok", "rejected_stale", "rejected_closed"},
          tab : Tabs,
          ref : Refs,
          expectedEpoch : 0..MaxEpoch]

-----------------------------------------------------------------------------
(* Initial state *)

Init ==
    /\ openTabs = [t \in {} |-> "none"]
    /\ tabEpoch = [t \in Tabs |-> 0]
    /\ tabRefs = [t \in Tabs |-> {}]
    /\ closedTabs = {}
    /\ lastActionResult = NoneResult

-----------------------------------------------------------------------------
(* Actions *)

\* Open a new tab bound to profile p. Closed tabs can never be reopened.
OpenTab(t, p) ==
    /\ t \in Tabs
    /\ p \in Profiles
    /\ t \notin DOMAIN openTabs
    /\ t \notin closedTabs
    /\ openTabs' = [x \in (DOMAIN openTabs) \cup {t} |->
                        IF x = t THEN p ELSE openTabs[x]]
    /\ tabRefs' = [tabRefs EXCEPT ![t] = {}]
    /\ lastActionResult' = NoneResult
    /\ UNCHANGED <<tabEpoch, closedTabs>>

\* Navigate an open tab: advances epoch and invalidates all prior snapshot refs.
Navigate(t) ==
    /\ t \in DOMAIN openTabs
    /\ tabEpoch[t] < MaxEpoch
    /\ tabEpoch' = [tabEpoch EXCEPT ![t] = @ + 1]
    /\ tabRefs' = [tabRefs EXCEPT ![t] = {}]
    /\ lastActionResult' = NoneResult
    /\ UNCHANGED <<openTabs, closedTabs>>

\* Take a ref-based snapshot of an open tab: advances epoch and replaces refs.
Snapshot(t, refs) ==
    /\ t \in DOMAIN openTabs
    /\ refs \subseteq Refs
    /\ tabEpoch[t] < MaxEpoch
    /\ tabEpoch' = [tabEpoch EXCEPT ![t] = @ + 1]
    /\ tabRefs' = [tabRefs EXCEPT ![t] = refs]
    /\ lastActionResult' = NoneResult
    /\ UNCHANGED <<openTabs, closedTabs>>

\* Attempt an action on ref r at expectedEpoch in tab t.
\* Succeeds iff t is open, expectedEpoch matches tabEpoch[t], and r is in tabRefs[t].
ActOnRef(t, r, expectedEpoch) ==
    /\ t \in Tabs
    /\ r \in Refs
    /\ expectedEpoch \in 0..MaxEpoch
    /\ IF t \in DOMAIN openTabs
          /\ expectedEpoch = tabEpoch[t]
          /\ r \in tabRefs[t]
       THEN lastActionResult' = [kind |-> "ok",
                                 tab |-> t,
                                 ref |-> r,
                                 expectedEpoch |-> expectedEpoch]
       ELSE IF t \in closedTabs \/ t \notin DOMAIN openTabs
            THEN lastActionResult' = [kind |-> "rejected_closed",
                                      tab |-> t,
                                      ref |-> r,
                                      expectedEpoch |-> expectedEpoch]
            ELSE lastActionResult' = [kind |-> "rejected_stale",
                                      tab |-> t,
                                      ref |-> r,
                                      expectedEpoch |-> expectedEpoch]
    /\ UNCHANGED <<openTabs, tabEpoch, tabRefs, closedTabs>>

\* Close an open tab permanently: removes it from openTabs, clears its refs,
\* and records it in closedTabs.
CloseTab(t) ==
    /\ t \in DOMAIN openTabs
    /\ openTabs' = [x \in (DOMAIN openTabs) \ {t} |-> openTabs[x]]
    /\ closedTabs' = closedTabs \cup {t}
    /\ tabRefs' = [tabRefs EXCEPT ![t] = {}]
    /\ lastActionResult' = NoneResult
    /\ UNCHANGED <<tabEpoch>>

-----------------------------------------------------------------------------
(* Next-state relation and specification *)

Next ==
    \/ \E t \in Tabs, p \in Profiles : OpenTab(t, p)
    \/ \E t \in Tabs : Navigate(t)
    \/ \E t \in Tabs, refs \in SUBSET Refs : Snapshot(t, refs)
    \/ \E t \in Tabs, r \in Refs, e \in 0..MaxEpoch : ActOnRef(t, r, e)
    \/ \E t \in Tabs : CloseTab(t)

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Safety Invariants *)

TypeOK ==
    /\ DOMAIN openTabs \subseteq Tabs
    /\ \A t \in DOMAIN openTabs : openTabs[t] \in Profiles
    /\ tabEpoch \in [Tabs -> 0..MaxEpoch]
    /\ tabRefs \in [Tabs -> SUBSET Refs]
    /\ closedTabs \subseteq Tabs
    /\ lastActionResult \in ActionResults

\* Open tabs and closed tabs are strictly disjoint, and every open tab
\* belongs to a valid profile.
ProfileIsolation ==
    /\ (DOMAIN openTabs \cap closedTabs) = {}
    /\ \A t \in DOMAIN openTabs : openTabs[t] \in Profiles

\* An action succeeds only if the tab is open, expectedEpoch equals the tab's
\* current epoch, and the target ref is present in the tab's current snapshot.
NoStaleRefAction ==
    lastActionResult.kind = "ok" =>
        /\ lastActionResult.tab \in DOMAIN openTabs
        /\ lastActionResult.expectedEpoch = tabEpoch[lastActionResult.tab]
        /\ lastActionResult.ref \in tabRefs[lastActionResult.tab]

\* Closed tabs hold no active refs and are never open.
ClosedTabHasNoRefs ==
    \A t \in closedTabs :
        /\ t \notin DOMAIN openTabs
        /\ tabRefs[t] = {}

-----------------------------------------------------------------------------
(* Temporal Action Properties *)

\* Once opened, a tab's bound profile never changes.
ProfileIsolationStep ==
    [][\A t \in (DOMAIN openTabs \cap DOMAIN openTabs') :
        openTabs'[t] = openTabs[t]]_vars

\* Per-tab epochs are monotonically non-decreasing across all steps.
MonotonicEpoch ==
    [][\A t \in Tabs : tabEpoch'[t] >= tabEpoch[t]]_vars

\* Closed tabs stay closed forever and cannot be navigated, snapshotted,
\* or successfully acted upon.
ClosedTabImmutable ==
    [][\A t \in closedTabs :
        /\ t \in closedTabs'
        /\ t \notin DOMAIN openTabs'
        /\ tabEpoch'[t] = tabEpoch[t]
        /\ tabRefs'[t] = tabRefs[t]
        /\ (lastActionResult'.kind = "ok" => lastActionResult'.tab # t)]_vars

=============================================================================
