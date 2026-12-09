import React, { useCallback, useEffect, useRef, useState } from "react";

import { payrollApi } from "./api";
import { exactAmount } from "./amount";
import { errorMessage, label } from "./paymentLabels";
import { Button } from "../ui/button";
import { Card, CardContent, CardHeader } from "../ui/card";
import { Input } from "../ui/input";
import { Label } from "../ui/label";

type UsdPayout = {
  id: number;
  payout_status: string;
  request_status: string | null;
  transaction_status: string | null;
  amount_minor: number;
  account_mask: string;
  provider_request_id: string | null;
  can_release: boolean;
  can_verify_rejection: boolean;
  can_verify_undispatched: boolean;
  can_reconcile: boolean;
  can_relink: boolean;
  failure_reason: string | null;
  pto_reconciliation_required: boolean;
  settled: boolean;
};

type UsdLine = {
  employment_id: number;
  name: string;
  amount_minor: number;
  account_mask: string;
  blockers: string[];
  payout: UsdPayout | null;
};

type UsdReview = {
  currency: string;
  can_manage: boolean;
  writes_enabled: boolean;
  lines: UsdLine[];
};

type MercuryUsdPaymentsProps = {
  companyId: string;
  runId: string;
};

const providerStatusLabel = (status: string) =>
  status === "pendingApproval"
    ? "Pending approval"
    : status.charAt(0).toUpperCase() + status.slice(1);

const achLabels: Record<string, string> = {
  bank_profile_incomplete:
    "In Employee records, enter the account holder and account number, a 9-digit routing number, and checking or savings. Set the bank country to US and the account currency to USD.",
  mercury_recovery_no_unique_match:
    "Mercury did not return one matching approval request. This payout stays on hold.",
  mercury_recovery_incomplete:
    "Mercury's request list could not be checked in full. This payout stays on hold.",
  mercury_rejection_unverified:
    "Miru could not verify that this request was rejected before approval. This payout stays on hold.",
  pre_network_dispatch_unavailable:
    "Miru can no longer verify that it stopped before sending this request. The payout stays on hold.",
  pre_network_dispatch_changed:
    "The original payout details have changed. This payout stays on hold.",
  pre_network_receipt_invalid:
    "This verification is no longer valid. Verify again if the option is available.",
};

const achLabel = (code: string) => achLabels[code] || label(code);

const MercuryUsdPaymentsReview = ({
  companyId,
  runId,
}: MercuryUsdPaymentsProps) => {
  const [review, setReview] = useState<UsdReview | null>(null);
  const [recipientIds, setRecipientIds] = useState<Record<number, string>>({});
  const [requestIds, setRequestIds] = useState<Record<number, string>>({});
  const [verification, setVerification] = useState<{
    payoutId: number;
    token: string;
  } | null>(null);
  const [actionError, setActionError] = useState("");
  const [reviewUnavailable, setReviewUnavailable] = useState(false);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const reviewRequest = useRef<InstanceType<
    typeof window.AbortController
  > | null>(null);
  const resumeButton = useRef<React.ElementRef<typeof Button>>(null);
  const controlsDisabled = busy || loading || reviewUnavailable;

  useEffect(() => {
    if (verification && !controlsDisabled) resumeButton.current?.focus();
  }, [verification, controlsDisabled]);

  const loadReview = useCallback(async () => {
    reviewRequest.current?.abort();
    setVerification(null);
    const controller = new window.AbortController();
    reviewRequest.current = controller;
    setLoading(true);
    try {
      const response = await payrollApi.mercuryUsd(
        runId,
        companyId,
        controller.signal
      );
      if (!controller.signal.aborted) {
        setReview(response.data.mercury_usd_payments);
        setReviewUnavailable(false);
      }
    } catch {
      if (!controller.signal.aborted) setReviewUnavailable(true);
    } finally {
      if (!controller.signal.aborted) setLoading(false);
    }
  }, [companyId, runId]);

  useEffect(() => {
    void loadReview();

    return () => reviewRequest.current?.abort();
  }, [loadReview]);

  const run = async (
    action: (
      signal: InstanceType<typeof window.AbortController>["signal"]
    ) => Promise<unknown>,
    reload = true
  ) => {
    const controller = reviewRequest.current;
    if (controlsDisabled || !controller || controller.signal.aborted) return;

    setBusy(true);
    setActionError("");
    setVerification(null);
    try {
      await action(controller.signal);
    } catch (failure) {
      reload = true;
      if (!controller.signal.aborted) {
        setActionError(errorMessage(failure, achLabel));
      }
    }

    if (controller.signal.aborted) return;

    if (reload) await loadReview();
    setBusy(false);
  };

  return (
    <Card>
      <CardHeader>
        <h2 className="text-lg font-semibold">US ACH payouts</h2>
        <p className="text-sm text-muted-foreground">
          Pay an approved USD consultant from Mercury by ACH. Mercury still
          requires dashboard approval before the money moves.
          {review && !loading && !reviewUnavailable && !review.writes_enabled
            ? " Writes are off, so a matched recipient can be saved but not sent."
            : ""}
        </p>
      </CardHeader>
      <CardContent className="space-y-4">
        {loading && <p role="status">Loading ACH payouts…</p>}
        {actionError && (
          <p className="text-sm text-destructive" role="alert">
            {actionError}
          </p>
        )}
        {reviewUnavailable && (
          <div className="flex flex-wrap items-center gap-2">
            <p className="text-sm text-destructive" role="alert">
              ACH payout status could not be loaded. Retry before taking another
              action.
            </p>
            <Button
              type="button"
              variant="outline"
              disabled={busy || loading}
              onClick={() => void loadReview()}
            >
              Retry loading ACH payouts
            </Button>
          </div>
        )}
        {!loading && !reviewUnavailable && review?.lines.length === 0 && (
          <p className="text-sm text-muted-foreground">
            No USD consultant lines are on this run.
          </p>
        )}
        {review?.lines.map(line => {
          const blocked = line.blockers.length > 0;
          const payout = line.payout;
          const receipt =
            verification?.payoutId === payout?.id ? verification : null;

          return (
            <div
              key={line.employment_id}
              className="space-y-3 rounded-md border border-border p-3"
            >
              <div>
                <p className="font-medium">{line.name}</p>
                <p className="text-sm text-muted-foreground">
                  {exactAmount(String(line.amount_minor), "USD")} · account
                  ending {payout?.account_mask ?? line.account_mask}
                  {payout ? ` · Payout: ${label(payout.payout_status)}` : ""}
                </p>
                {(payout?.request_status || payout?.transaction_status) && (
                  <p
                    className="flex flex-wrap gap-x-3 text-sm text-muted-foreground"
                    role="status"
                  >
                    {payout.request_status && (
                      <span>
                        Mercury request:{" "}
                        {providerStatusLabel(payout.request_status)}
                      </span>
                    )}
                    {payout.transaction_status && (
                      <span>
                        Bank transaction:{" "}
                        {providerStatusLabel(payout.transaction_status)}
                      </span>
                    )}
                  </p>
                )}
              </div>
              {blocked && (
                <ul className="list-disc pl-5 text-sm text-destructive">
                  {line.blockers.map(code => (
                    <li key={code}>{achLabel(code)}</li>
                  ))}
                </ul>
              )}
              {review.can_manage && (!payout || payout.can_relink) && (
                <form
                  className="flex flex-wrap items-end gap-3"
                  onSubmit={event => {
                    event.preventDefault();
                    run(() =>
                      payrollApi.linkMercuryUsd(runId, companyId, {
                        employment_id: line.employment_id,
                        recipient_id: recipientIds[line.employment_id] || "",
                      })
                    );
                  }}
                >
                  <div className="min-w-[16rem] flex-1 space-y-1">
                    <Label htmlFor={`usd-recipient-${line.employment_id}`}>
                      Mercury recipient ID
                    </Label>
                    <Input
                      id={`usd-recipient-${line.employment_id}`}
                      disabled={controlsDisabled}
                      required
                      value={recipientIds[line.employment_id] || ""}
                      onChange={event =>
                        setRecipientIds({
                          ...recipientIds,
                          [line.employment_id]: event.target.value,
                        })
                      }
                    />
                  </div>
                  <Button disabled={controlsDisabled || blocked} type="submit">
                    Match recipient
                  </Button>
                </form>
              )}
              {review.can_manage &&
                payout?.payout_status === "unsent" &&
                !payout.can_relink && (
                  <Button
                    disabled={
                      controlsDisabled || blocked || !review.writes_enabled
                    }
                    type="button"
                    onClick={() =>
                      run(() =>
                        payrollApi.mercuryUsdAction(
                          runId,
                          String(payout.id),
                          "submit",
                          companyId
                        )
                      )
                    }
                  >
                    Send ACH for approval
                  </Button>
                )}
              {(payout?.can_release || payout?.can_verify_rejection) && (
                <Button
                  disabled={controlsDisabled}
                  type="button"
                  variant="outline"
                  onClick={() =>
                    run(async () => {
                      await payrollApi.mercuryUsdAction(
                        runId,
                        String(payout.id),
                        payout.can_verify_rejection
                          ? "release_rejected"
                          : "release",
                        companyId
                      );

                      setRecipientIds(ids => ({
                        ...ids,
                        [line.employment_id]: "",
                      }));
                    })
                  }
                >
                  {payout.can_verify_rejection
                    ? "Verify rejection and release"
                    : "Release unsent payout"}
                </Button>
              )}
              {payout?.payout_status === "submission_uncertain" && (
                <p className="text-sm text-muted-foreground">
                  Confirm the request in Mercury before starting another payout.
                </p>
              )}
              {payout?.payout_status === "held_before_sending" &&
                review.can_manage &&
                !payout.can_verify_undispatched && (
                  <p role="status" className="text-sm text-muted-foreground">
                    Verification is unavailable, so the payout stays on hold.
                  </p>
                )}
              {review.can_manage && payout?.can_verify_undispatched && (
                <div className="space-y-2">
                  <p
                    className="text-sm text-muted-foreground empty:sr-only"
                    role="status"
                  >
                    {receipt &&
                      "Miru has no record of sending this request to Mercury. Verification expires after 10 minutes."}
                  </p>
                  {receipt ? (
                    <Button
                      ref={resumeButton}
                      disabled={controlsDisabled}
                      type="button"
                      onClick={() => {
                        const amount = exactAmount(
                          String(payout.amount_minor),
                          "USD"
                        );

                        const confirmed = window.confirm(
                          `Send the original ${amount} ACH request for ${line.name} to the account ending ${payout.account_mask} for Mercury approval?`
                        );

                        if (!confirmed) return;

                        void run(signal =>
                          payrollApi.resumeMercuryUsdOriginal(
                            runId,
                            String(payout.id),
                            companyId,
                            receipt.token,
                            signal
                          )
                        );
                      }}
                    >
                      Resume original request
                    </Button>
                  ) : (
                    <Button
                      disabled={controlsDisabled}
                      type="button"
                      variant="outline"
                      onClick={() =>
                        void run(async signal => {
                          const response =
                            await payrollApi.verifyMercuryUsdUndispatched(
                              runId,
                              String(payout.id),
                              companyId,
                              signal
                            );
                          if (!signal.aborted) {
                            setVerification({
                              payoutId: payout.id,
                              token: response.data.resume_token,
                            });
                          }
                        }, false)
                      }
                    >
                      Verify undispatched
                    </Button>
                  )}
                </div>
              )}
              {payout?.pto_reconciliation_required && (
                <p role="status" className="text-sm text-muted-foreground">
                  PTO reconciliation is pending. Refresh Mercury status to
                  retry. Invoices stay on hold during reconciliation.
                </p>
              )}
              {payout?.can_reconcile && (
                <form
                  className="flex flex-wrap items-end gap-3"
                  onSubmit={event => {
                    event.preventDefault();
                    run(() =>
                      payrollApi.mercuryUsdAction(
                        runId,
                        String(payout.id),
                        "reconcile",
                        companyId,
                        { request_id: requestIds[payout.id]?.trim() }
                      )
                    );
                  }}
                >
                  <div className="min-w-[16rem] flex-1 space-y-1">
                    <Label htmlFor={`usd-request-${payout.id}`}>
                      Mercury approval request ID
                    </Label>
                    <Input
                      id={`usd-request-${payout.id}`}
                      disabled={controlsDisabled}
                      required
                      value={requestIds[payout.id] || ""}
                      onChange={event =>
                        setRequestIds({
                          ...requestIds,
                          [payout.id]: event.target.value,
                        })
                      }
                    />
                  </div>
                  <Button
                    disabled={
                      controlsDisabled || !requestIds[payout.id]?.trim()
                    }
                    type="submit"
                  >
                    Link original Mercury request
                  </Button>
                  <Button
                    type="button"
                    variant="outline"
                    disabled={controlsDisabled}
                    onClick={() =>
                      run(() =>
                        payrollApi.mercuryUsdAction(
                          runId,
                          String(payout.id),
                          "reconcile",
                          companyId,
                          { discover: true }
                        )
                      )
                    }
                  >
                    Find matching Mercury request
                  </Button>
                </form>
              )}
              {payout?.provider_request_id && (
                <Button
                  disabled={controlsDisabled}
                  type="button"
                  variant="outline"
                  onClick={() =>
                    run(() =>
                      payrollApi.mercuryUsdAction(
                        runId,
                        String(payout.id),
                        "refresh",
                        companyId
                      )
                    )
                  }
                >
                  Refresh Mercury status
                </Button>
              )}
            </div>
          );
        })}
      </CardContent>
    </Card>
  );
};

const MercuryUsdPaymentsPanel = (props: MercuryUsdPaymentsProps) => (
  <MercuryUsdPaymentsReview
    key={`${props.companyId}:${props.runId}`}
    {...props}
  />
);

export default MercuryUsdPaymentsPanel;
