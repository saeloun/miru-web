import React, { useEffect, useState } from "react";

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

const MercuryUsdPaymentsPanel = ({
  companyId,
  runId,
}: {
  companyId: string;
  runId: string;
}) => {
  const [review, setReview] = useState<UsdReview | null>(null);
  const [recipientIds, setRecipientIds] = useState<Record<number, string>>({});
  const [requestIds, setRequestIds] = useState<Record<number, string>>({});
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);

  const load = (
    signal?: InstanceType<typeof window.AbortController>["signal"]
  ) =>
    payrollApi
      .mercuryUsd(runId, companyId, signal)
      .then(response => setReview(response.data.mercury_usd_payments));

  useEffect(() => {
    const controller = new window.AbortController();
    load(controller.signal).catch(failure => {
      if (!controller.signal.aborted) setError(errorMessage(failure));
    });

    return () => controller.abort();
    // Reload only when the run changes. load closes over the current ids.
  }, [companyId, runId]);

  const run = async (action: () => Promise<unknown>) => {
    setBusy(true);
    setError("");
    try {
      await action();
      await load();
    } catch (failure) {
      setError(errorMessage(failure));
      await load().catch(() => setReview(null));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Card>
      <CardHeader>
        <h2 className="text-lg font-semibold">US ACH payouts</h2>
        <p className="text-sm text-muted-foreground">
          Pay an approved USD consultant from Mercury by ACH. Mercury still
          requires dashboard approval before the money moves.
          {review && !review.writes_enabled
            ? " Writes are off, so a matched recipient can be saved but not sent."
            : ""}
        </p>
      </CardHeader>
      <CardContent className="space-y-4">
        {review?.lines.length === 0 && (
          <p className="text-sm text-muted-foreground">
            No USD consultant lines are on this run.
          </p>
        )}
        {review?.lines.map(line => {
          const blocked = line.blockers.length > 0;
          const payout = line.payout;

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
                  {payout ? ` · ${label(payout.payout_status)}` : ""}
                </p>
              </div>
              {blocked && (
                <ul className="list-disc pl-5 text-sm text-destructive">
                  {line.blockers.map(code => (
                    <li key={code}>{label(code)}</li>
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
                  <Button disabled={busy || blocked} type="submit">
                    Match recipient
                  </Button>
                </form>
              )}
              {review.can_manage &&
                payout?.payout_status === "unsent" &&
                !payout.can_relink && (
                  <Button
                    disabled={busy || blocked || !review?.writes_enabled}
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
              {payout?.payout_status === "submission_uncertain" && (
                <p className="text-sm text-muted-foreground">
                  Confirm the request in Mercury before starting another payout.
                </p>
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
                    disabled={busy || !requestIds[payout.id]?.trim()}
                    type="submit"
                  >
                    Link original Mercury request
                  </Button>
                </form>
              )}
              {payout?.provider_request_id && (
                <Button
                  disabled={busy}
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
        {error && (
          <p className="text-sm text-destructive" role="alert">
            {error}
          </p>
        )}
      </CardContent>
    </Card>
  );
};

export default MercuryUsdPaymentsPanel;
