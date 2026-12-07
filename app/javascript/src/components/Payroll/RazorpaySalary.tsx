import React, { useCallback, useEffect, useId, useRef, useState } from "react";
import { isAxiosError } from "axios";

import {
  RazorpayRecoveryEvidence,
  RazorpayReplacementApproval,
  RazorpaySalary as SalaryReview,
  payrollApi,
} from "./api";
import BankCreditForm from "./BankCreditForm";
import RemittanceDocuments from "./RemittanceDocuments";
import { errorMessage, label as paymentLabel } from "./paymentLabels";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { Card, CardContent, CardHeader } from "../ui/card";
import { Input } from "../ui/input";
import { Label } from "../ui/label";

const rupees = (minor: number | null | undefined) =>
  typeof minor === "number" ? `₹${(minor / 100).toFixed(2)}` : "—";

const creditMessages = {
  awaiting_confirmation: "Waiting for Accounts to confirm beneficiary credit.",
  confirmed: "Beneficiary credit confirmed and payroll items settled.",
  settlement_review:
    "Bank credit recorded. Review the reserved payroll items, then retry with the same evidence.",
  reversed_review:
    "The bank reversed this payout. Review the expense and PTO records before paying again.",
};

const issueLabel = (code: string) =>
  ({
    razorpay_writes_disabled:
      "Set MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT to test or live, matching the Razorpay key, before checking or paying.",
    razorpayx_not_configured:
      "Save a RazorpayX API key id and secret in Payment settings.",
    razorpay_payout_authentication_declined:
      "RazorpayX rejected the payout credentials. Update the API keys in Payment settings before trying again.",
    razorpay_payout_not_sent:
      "Miru could not connect to RazorpayX. The payout was not sent. Try again when the connection is available.",
    razorpay_key_environment_unknown:
      "The Razorpay key must start with rzp_test_ or rzp_live_.",
    razorpayx_account_missing:
      "Enter the RazorpayX funding account number in Payment settings.",
    razorpay_payout_source_changed:
      "Reconcile any existing payout with its original funding account before sending another.",
    bank_not_validated:
      "Check this bank account with RazorpayX before sending salary.",
    bank_validation_pending:
      "RazorpayX has not finished checking this account. Refresh in a moment.",
    bank_account_invalid:
      "RazorpayX does not accept this account. Correct the bank profile before paying.",
    bank_validation_failed:
      "RazorpayX could not check this account. Refresh or try the check again.",
    bank_name_needs_review:
      "The bank's registered name differs from the profile. Confirm it before paying.",
    bank_name_not_pending_review:
      "This name is not waiting for confirmation. Refresh the salary list.",
    bank_details_changed:
      "The bank profile changed. Check the account again before paying.",
    bank_details_changed_after_payout:
      "A RazorpayX payout already started for the previous bank details. Do not send another.",
    bank_already_paid: "A RazorpayX payout already exists for this person.",
    razorpay_salary_activity:
      "Reconcile the existing RazorpayX payout before sending another payment.",
    submission_outcome_unknown:
      "RazorpayX has not confirmed the payout. Check its status before taking further action.",
    payout_readback_invalid_id: "Enter a valid RazorpayX payout ID.",
    payout_readback_unverified:
      "RazorpayX could not verify this payout against the saved submission. The payout stays on hold.",
    approved_amount_changed:
      "The approved amount changed. Check the account again on the current revision.",
    bank_validation_not_active:
      "Confirm the account only after RazorpayX reports it active.",
    run_not_approved:
      "Both assigned reviewers must approve the current revision before paying.",
    pto_reservation_revision_changed: paymentLabel(
      "pto_reservation_revision_changed"
    ),
    reimbursement_reservation_revision_changed: paymentLabel(
      "pto_reservation_revision_changed"
    ),
    funding_not_india: "This consultant is not funded from the India account.",
    bank_profile_incomplete:
      "Complete the consultant's India bank profile before checking the account.",
    credit_amount_invalid:
      "Enter the exact INR amount credited to the beneficiary.",
    credit_amount_mismatch:
      "The confirmed credit must match the approved INR payout amount.",
    credit_date_invalid: "Enter the credit date shown on the bank statement.",
    credit_reference_invalid: "Enter the bank transaction reference.",
    credit_payout_not_processed:
      "Ask the payroll owner to refresh the payout status before confirming credit.",
    credit_payout_line_changed:
      "The payout needs reconciliation against its original approved payroll revision.",
    razorpay_credit_requires_live_source:
      "Verify the payout against its original live RazorpayX funding account.",
  }[code] || code.replace(/_/g, " "));

const requiresFreshRevision = (review: SalaryReview | null) =>
  review?.lines.some(line =>
    line.blockers.some(
      blocker =>
        blocker === "pto_reservation_revision_changed" ||
        blocker === "reimbursement_reservation_revision_changed"
    )
  );

const evidenceLabels = {
  bank_statement: "bank statement",
  provider_receipt: "provider receipt",
};

type RecoveryEvidenceProps = {
  companyId: string;
  runId: string;
  payoutId: number;
  revisionDigest: string;
};

const RecoveryEvidence = ({
  companyId,
  runId,
  payoutId,
  revisionDigest,
}: RecoveryEvidenceProps) => {
  const fieldId = useId();
  const [data, setData] = useState<RazorpayRecoveryEvidence>();
  const [error, setError] = useState("");
  const [saved, setSaved] = useState<"evidence" | "return">();
  const [saving, setSaving] = useState<
    "evidence" | "return" | "review" | "credit" | "credit-refresh"
  >();
  const active = useRef<InstanceType<typeof window.AbortController>>();
  const command = useRef<string>();
  const errorAlert = useRef<HTMLParagraphElement>(null);
  const focusCreditError = useRef(false);
  const creditStatus = useRef<HTMLParagraphElement>(null);
  const focusCreditStatus = useRef(false);
  const bankReturn = data?.bank_return;
  const replacementCredit = data?.replacement_credit;
  const bankStatements = data?.recovery_documents.filter(document =>
    bankReturn?.statement_ids?.includes(document.id)
  );

  const loadEvidence = useCallback(
    async (signal: InstanceType<typeof window.AbortController>["signal"]) => {
      const response = await payrollApi.razorpayRecoveryEvidence(
        runId,
        payoutId,
        companyId,
        signal
      );
      if (!signal.aborted) setData(response.data);
    },
    [companyId, runId, payoutId]
  );

  useEffect(() => {
    const request = new window.AbortController();
    active.current = request;
    loadEvidence(request.signal).catch(reason => {
      if (!request.signal.aborted) setError(errorMessage(reason, issueLabel));
    });

    return () => request.abort();
  }, [loadEvidence]);

  useEffect(() => {
    if (focusCreditError.current && errorAlert.current) {
      focusCreditError.current = false;
      errorAlert.current.focus();
    }
  }, [error]);

  useEffect(() => {
    if (focusCreditStatus.current && creditStatus.current) {
      focusCreditStatus.current = false;
      creditStatus.current.focus();
    }
  }, [replacementCredit]);

  const submit = async (form: React.ElementRef<"form">) => {
    const request = active.current;
    if (!request || request.signal.aborted || saving) return;

    const body = new FormData(form);
    command.current ||= window.crypto.randomUUID();
    body.set("review_evidence[idempotency_key]", command.current);
    body.set("review_evidence[expected_digest]", revisionDigest);
    setSaving("evidence");
    setError("");
    setSaved(undefined);
    try {
      const response = await payrollApi.recordRazorpayRecoveryEvidence(
        runId,
        payoutId,
        companyId,
        body,
        request.signal
      );
      if (request.signal.aborted) return;

      const document = response.data.recovery_document;
      setData(
        current =>
          current && {
            ...current,
            recovery_documents: [
              document,
              ...current.recovery_documents.filter(
                item => item.id !== document.id
              ),
            ],
          }
      );
      form.reset();
      command.current = undefined;
      await loadEvidence(request.signal).catch(() => {
        if (!request.signal.aborted) {
          setError(
            "Recovery evidence was saved. Reopen Recovery evidence to refresh the available bank statements."
          );
        }
      });
      if (request.signal.aborted) return;

      setSaved("evidence");
    } catch (reason) {
      if (!request.signal.aborted) setError(errorMessage(reason, issueLabel));
    } finally {
      if (!request.signal.aborted) setSaving(undefined);
    }
  };

  const submitBankReturn = async (form: React.ElementRef<"form">) => {
    const request = active.current;
    if (!request || request.signal.aborted || saving) return;

    const fields = new FormData(form);
    setSaving("return");
    setError("");
    setSaved(undefined);
    try {
      await payrollApi.recordRazorpayBankReturn(
        runId,
        payoutId,
        companyId,
        String(fields.get("statement_id") ?? ""),
        {
          expected_digest: revisionDigest,
          amount: String(fields.get("amount") ?? ""),
          returned_on: String(fields.get("returned_on") ?? ""),
          reference: String(fields.get("reference") ?? ""),
        },
        request.signal
      );
      if (request.signal.aborted) return;

      form.reset();
      setSaved("return");
      await loadEvidence(request.signal).catch(() => {
        if (!request.signal.aborted) {
          setData(current => current && { ...current, bank_return: undefined });
          setError(
            "The bank return was recorded. Reopen Recovery evidence to refresh the totals."
          );
        }
      });
    } catch (reason) {
      if (!request.signal.aborted) setError(errorMessage(reason, issueLabel));
    } finally {
      if (!request.signal.aborted) setSaving(undefined);
    }
  };

  const confirmFullReturn = async (form: React.ElementRef<"form">) => {
    const request = active.current;
    if (!request || request.signal.aborted || saving) return;

    const reason = String(new FormData(form).get("reason") ?? "").trim();
    setSaving("review");
    setError("");
    setSaved(undefined);
    try {
      const response = await payrollApi.confirmRazorpayFullReturn(
        runId,
        payoutId,
        companyId,
        { expected_digest: revisionDigest, reason },
        request.signal
      );
      if (request.signal.aborted) return;

      setData(
        current =>
          current && {
            ...current,
            can_confirm_full_return: false,
            return_review: response.data.return_review,
          }
      );
    } catch (error) {
      if (!request.signal.aborted) setError(errorMessage(error, issueLabel));
    } finally {
      if (!request.signal.aborted) setSaving(undefined);
    }
  };

  const recordReplacementCredit = async (form: React.ElementRef<"form">) => {
    const request = active.current;

    if (
      !request ||
      request.signal.aborted ||
      saving ||
      replacementCredit?.status !== "ready"
    ) {
      return;
    }

    const body = new FormData(form);

    body.set("payload[expected_digest]", revisionDigest);
    body.set("payload[preparation_id]", replacementCredit.preparation_id);
    setSaving("credit");
    setError("");
    setSaved(undefined);

    try {
      const response = await payrollApi.recordRazorpayReplacementCredit(
        runId,
        payoutId,
        companyId,
        body,
        request.signal
      );

      if (request.signal.aborted) return;

      form.reset();
      focusCreditStatus.current = true;
      setData(
        current =>
          current && {
            ...current,
            replacement_credit: response.data.replacement_credit,
          }
      );
    } catch (reason) {
      if (request.signal.aborted) return;

      focusCreditError.current = true;
      setError(errorMessage(reason, issueLabel));

      if (isAxiosError(reason) && reason.response?.status === 409) {
        setSaving("credit-refresh");
        await loadEvidence(request.signal).catch(() => undefined);
      }
    } finally {
      if (!request.signal.aborted) setSaving(undefined);
    }
  };

  return (
    <section
      aria-label="Payout recovery evidence"
      className="space-y-3 border-t pt-3"
    >
      {!data && !error && <p role="status">Loading recovery evidence…</p>}
      {error && (
        <p
          ref={errorAlert}
          role="alert"
          tabIndex={-1}
          className="text-sm text-destructive"
        >
          {error}
        </p>
      )}
      {saved && (
        <p role="status" className="text-sm">
          {saved === "return"
            ? "Bank return recorded."
            : "Recovery evidence saved."}
        </p>
      )}
      {data?.recovery_documents.length === 0 && (
        <p className="text-sm text-muted-foreground">
          No recovery evidence recorded.
        </p>
      )}
      {data?.recovery_documents.map(document => (
        <div key={document.id}>
          <Button asChild variant="outline">
            <a
              download
              href={payrollApi.razorpayRecoveryDownloadPath(
                runId,
                payoutId,
                companyId,
                document.id
              )}
            >
              Download {evidenceLabels[document.kind]} #{document.id}
            </a>
          </Button>
        </div>
      ))}
      {data?.can_record && (
        <form
          onSubmit={event => {
            event.preventDefault();
            void submit(event.currentTarget);
          }}
          onChange={() => {
            command.current = undefined;
            setSaved(undefined);
          }}
        >
          <fieldset disabled={Boolean(saving)} className="space-y-2">
            <div>
              <Label htmlFor={`${fieldId}-kind`}>Evidence type</Label>
              <select
                id={`${fieldId}-kind`}
                name="review_evidence[kind]"
                className="w-full rounded-md border bg-background p-2 text-sm"
              >
                <option value="bank_statement">Bank statement</option>
                <option value="provider_receipt">Provider receipt</option>
              </select>
            </div>
            <div>
              <Label htmlFor={`${fieldId}-reference`}>Evidence reference</Label>
              <Input
                id={`${fieldId}-reference`}
                name="review_evidence[reference]"
                autoComplete="off"
                required
                maxLength={200}
              />
            </div>
            <div>
              <Label htmlFor={`${fieldId}-file`}>
                Evidence file (PDF, JPEG or PNG; up to 5 MiB)
              </Label>
              <Input
                id={`${fieldId}-file`}
                name="review_evidence[file]"
                type="file"
                accept="application/pdf,image/jpeg,image/png"
                required
              />
            </div>
            <p className="text-sm text-muted-foreground">
              Saving evidence keeps the payout on hold.
            </p>
            <Button type="submit">
              {saving === "evidence"
                ? "Saving evidence…"
                : "Save recovery evidence"}
            </Button>
          </fieldset>
        </form>
      )}
      {bankReturn && (
        <div className="space-y-2 border-t pt-3">
          <h3 className="font-medium">Bank returns</h3>
          <dl className="space-y-1 text-sm" aria-busy={saving === "return"}>
            <div className="flex flex-wrap gap-x-2">
              <dt>Recorded return principal</dt>
              <dd>{rupees(bankReturn.recorded_minor)}</dd>
            </div>
            <div className="flex flex-wrap gap-x-2">
              <dt>Remaining principal to reconcile</dt>
              <dd>{rupees(bankReturn.remaining_minor)}</dd>
            </div>
          </dl>
          <p className="text-sm text-muted-foreground">
            Recording a bank return keeps the payout on hold.
          </p>
          {data?.can_record &&
            bankReturn.remaining_minor > 0 &&
            (bankStatements?.length ? (
              <form
                aria-label="Record bank return"
                onSubmit={event => {
                  event.preventDefault();
                  void submitBankReturn(event.currentTarget);
                }}
              >
                <fieldset disabled={Boolean(saving)} className="space-y-2">
                  <div>
                    <Label htmlFor={`${fieldId}-return-statement`}>
                      Bank statement for this reversal
                    </Label>
                    <select
                      id={`${fieldId}-return-statement`}
                      name="statement_id"
                      className="w-full rounded-md border bg-background p-2 text-sm"
                      defaultValue=""
                      required
                    >
                      <option value="" disabled>
                        Select a retained bank statement
                      </option>
                      {bankStatements.map(statement => (
                        <option key={statement.id} value={statement.id}>
                          Bank statement #{statement.id}
                        </option>
                      ))}
                    </select>
                  </div>
                  <div>
                    <Label htmlFor={`${fieldId}-return-amount`}>
                      Returned principal (INR)
                    </Label>
                    <Input
                      id={`${fieldId}-return-amount`}
                      name="amount"
                      inputMode="decimal"
                      pattern="[0-9]+(\.[0-9]{1,2})?"
                      required
                    />
                  </div>
                  <div>
                    <Label htmlFor={`${fieldId}-return-date`}>
                      Bank return date
                    </Label>
                    <Input
                      id={`${fieldId}-return-date`}
                      name="returned_on"
                      type="date"
                      required
                    />
                  </div>
                  <div>
                    <Label htmlFor={`${fieldId}-return-reference`}>
                      Bank return reference
                    </Label>
                    <Input
                      id={`${fieldId}-return-reference`}
                      name="reference"
                      autoComplete="off"
                      maxLength={200}
                      required
                    />
                  </div>
                  <Button type="submit">
                    {saving === "return"
                      ? "Recording bank return…"
                      : "Record bank return"}
                  </Button>
                </fieldset>
              </form>
            ) : (
              <p className="text-sm text-muted-foreground">
                Upload a bank statement for this reversal before recording a
                return.
              </p>
            ))}
          {data?.can_confirm_full_return && (
            <form
              aria-label="Confirm full bank return"
              onSubmit={event => {
                event.preventDefault();
                void confirmFullReturn(event.currentTarget);
              }}
            >
              <fieldset disabled={Boolean(saving)} className="space-y-2">
                <Label htmlFor={`${fieldId}-return-review-reason`}>
                  How did you verify the full return?
                </Label>
                <Input
                  id={`${fieldId}-return-review-reason`}
                  name="reason"
                  autoComplete="off"
                  maxLength={1000}
                  required
                />
                <Button type="submit">
                  {saving === "review"
                    ? "Confirming full return…"
                    : "Confirm full return"}
                </Button>
              </fieldset>
            </form>
          )}
          {data?.return_review && (
            <p role="status" className="text-sm">
              Full bank return confirmed. The payout remains on hold.
            </p>
          )}
        </div>
      )}
      {replacementCredit && (
        <div className="space-y-2 border-t pt-3">
          <h3 className="font-medium">Test replacement credit</h3>
          <p ref={creditStatus} role="status" tabIndex={-1} className="text-sm">
            {replacementCredit.status === "recorded" &&
              "Test replacement credit recorded. The original payout remains on hold."}
            {replacementCredit.status === "under_review" &&
              "Replacement credit is under review."}
            {replacementCredit.status === "held" &&
              "Replacement credit is on hold."}
          </p>
          {data?.can_record && replacementCredit.status === "ready" && (
            <form
              aria-label="Record test replacement credit"
              onSubmit={event => {
                event.preventDefault();
                void recordReplacementCredit(event.currentTarget);
              }}
            >
              <fieldset disabled={Boolean(saving)} className="space-y-2">
                <div>
                  <Label htmlFor={`${fieldId}-credit-amount`}>
                    Credited amount (INR)
                  </Label>
                  <Input
                    id={`${fieldId}-credit-amount`}
                    name="payload[amount]"
                    inputMode="decimal"
                    pattern="[0-9]+(\.[0-9]{1,2})?"
                    required
                  />
                </div>
                <div>
                  <Label htmlFor={`${fieldId}-credit-date`}>
                    Beneficiary credit date
                  </Label>
                  <Input
                    id={`${fieldId}-credit-date`}
                    name="payload[credited_on]"
                    type="date"
                    required
                  />
                </div>
                <div>
                  <Label htmlFor={`${fieldId}-credit-reference`}>
                    Beneficiary credit reference
                  </Label>
                  <Input
                    id={`${fieldId}-credit-reference`}
                    name="payload[reference]"
                    autoComplete="off"
                    maxLength={200}
                    required
                  />
                </div>
                <div>
                  <Label htmlFor={`${fieldId}-credit-file`}>
                    Beneficiary credit receipt
                  </Label>
                  <Input
                    id={`${fieldId}-credit-file`}
                    name="payload[file]"
                    type="file"
                    accept="application/pdf,image/png,image/jpeg"
                    required
                  />
                </div>
                <Button type="submit">
                  {saving === "credit"
                    ? "Recording credit…"
                    : "Record test replacement credit"}
                </Button>
              </fieldset>
            </form>
          )}
        </div>
      )}
    </section>
  );
};

const ReplacementApproval = ({
  companyId,
  runId,
  payoutId,
  revisionDigest,
}: RecoveryEvidenceProps) => {
  const [approval, setApproval] = useState<RazorpayReplacementApproval>();
  const [error, setError] = useState("");
  const [saving, setSaving] = useState(false);
  const active = useRef<InstanceType<typeof window.AbortController>>();

  useEffect(() => {
    const request = new window.AbortController();
    active.current = request;
    payrollApi
      .razorpayReplacementApproval(
        runId,
        payoutId,
        companyId,
        revisionDigest,
        request.signal
      )
      .then(({ data }) => {
        if (!request.signal.aborted) setApproval(data.replacement_approval);
      })
      .catch(reason => {
        if (!request.signal.aborted) setError(errorMessage(reason, issueLabel));
      });

    return () => request.abort();
  }, [companyId, runId, payoutId, revisionDigest]);

  const changeReplacement = async (
    action?: "submit_replacement" | "readback_replacement"
  ) => {
    const request = active.current;
    if (!request || request.signal.aborted || saving || !approval) return;

    setSaving(true);
    setError("");
    try {
      if (action) {
        if (approval.status !== "recorded" || !approval.preparation_id) return;

        if (
          action === "submit_replacement"
            ? !approval.can_resume
            : !approval.can_readback
        ) {
          return;
        }

        await payrollApi.razorpayReplacementDispatch(
          runId,
          payoutId,
          companyId,
          action,
          approval.preparation_id,
          revisionDigest,
          request.signal
        );

        const { data } = await payrollApi.razorpayReplacementApproval(
          runId,
          payoutId,
          companyId,
          revisionDigest,
          request.signal
        );

        if (!request.signal.aborted) setApproval(data.replacement_approval);
      } else if (approval.status === "ready") {
        const { data } = await payrollApi.recordRazorpayReplacementApproval(
          runId,
          payoutId,
          companyId,
          revisionDigest,
          request.signal
        );

        if (!request.signal.aborted) setApproval(data.replacement_approval);
      } else if (approval.status === "recorded" && approval.id) {
        const { data } = await payrollApi.prepareRazorpayReplacement(
          runId,
          payoutId,
          companyId,
          approval.id,
          revisionDigest,
          request.signal
        );

        if (!request.signal.aborted) {
          setApproval({
            ...approval,
            preparation_id: data.replacement_preparation.id,
          });
        }
      }
    } catch (reason) {
      if (!request.signal.aborted) setError(errorMessage(reason, issueLabel));
    } finally {
      if (!request.signal.aborted) setSaving(false);
    }
  };

  return (
    <section
      aria-label="Payout recovery evidence"
      className="space-y-3 border-t pt-3 text-sm"
    >
      {!approval && !error && (
        <p role="status">Loading replacement approval…</p>
      )}
      {error && (
        <p role="alert" className="text-destructive">
          {error}
        </p>
      )}
      {approval?.status === "awaiting_full_return" && (
        <p>Accounts needs to confirm the full bank return.</p>
      )}
      {approval?.status === "awaiting_payroll_approvals" && (
        <p>A newer payroll revision needs Accounts and Owner approval.</p>
      )}
      {approval?.status === "ready" && (
        <>
          <p>
            Record replacement approval for payroll revision{" "}
            {approval.revision_number}. This action sends no payment. The payout
            stays on hold.
          </p>
          <Button
            type="button"
            disabled={saving}
            onClick={() => void changeReplacement()}
          >
            {saving ? "Recording approval…" : "Record replacement approval"}
          </Button>
        </>
      )}
      {approval?.status === "recorded" && (
        <>
          <p role="status">
            {approval.preparation_id
              ? "Replacement prepared. The original payout remains on hold."
              : `Replacement approval recorded for payroll revision ${approval.revision_number}. The payout remains on hold.`}
          </p>
          {approval.id && !approval.preparation_id && (
            <Button
              type="button"
              disabled={saving}
              onClick={() => void changeReplacement()}
            >
              {saving ? "Preparing replacement…" : "Prepare replacement payout"}
            </Button>
          )}
          {approval.dispatch_status && (
            <p role="status">
              Test replacement status: {paymentLabel(approval.dispatch_status)}
            </p>
          )}
          {approval.can_resume && (
            <Button
              type="button"
              disabled={saving}
              onClick={() => void changeReplacement("submit_replacement")}
            >
              Resume test replacement
            </Button>
          )}
          {approval.can_readback && (
            <Button
              type="button"
              variant="outline"
              disabled={saving}
              onClick={() => void changeReplacement("readback_replacement")}
            >
              Read test replacement status
            </Button>
          )}
        </>
      )}
    </section>
  );
};

const RazorpaySalaryPanel = ({
  companyId,
  runId,
  onChanged,
}: {
  companyId: string;
  runId: string;
  onChanged: () => void;
}) => {
  const [data, setData] = useState<SalaryReview | null>(null);
  const [loadError, setLoadError] = useState("");
  const [actionError, setActionError] = useState("");
  const [notice, setNotice] = useState("");
  const [busy, setBusy] = useState(false);
  const [refresh, setRefresh] = useState(0);
  const [documentsPayoutId, setDocumentsPayoutId] = useState<number>();
  const [evidencePayoutId, setEvidencePayoutId] = useState<number>();
  const generation = useRef(0);

  useEffect(() => {
    const controller = new window.AbortController();
    const currentGeneration = ++generation.current;
    payrollApi
      .razorpaySalary(runId, companyId, controller.signal)
      .then(response => {
        if (
          !controller.signal.aborted &&
          generation.current === currentGeneration
        ) {
          setData(response.data.razorpay_salary);
          setLoadError("");
        }
      })
      .catch(reason => {
        if (
          !controller.signal.aborted &&
          generation.current === currentGeneration
        ) {
          setLoadError(errorMessage(reason, issueLabel));
        }
      });

    return () => controller.abort();
  }, [companyId, runId, refresh]);

  const perform = async (
    action: () => Promise<{ data: { razorpay_salary: SalaryReview } }>
  ) => {
    generation.current += 1;
    setBusy(true);
    setActionError("");
    setNotice("");
    try {
      const {
        data: { razorpay_salary: review },
      } = await action();
      setData(review);
      setNotice("RazorpayX salary status updated.");

      return review;
    } catch (reason) {
      setActionError(errorMessage(reason, issueLabel));

      return null;
    } finally {
      setBusy(false);
    }
  };

  return (
    <Card role="region" aria-label="RazorpayX salary">
      <CardHeader>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 className="text-lg font-semibold">Salary via RazorpayX</h2>
            <p className="text-sm text-muted-foreground">
              India consultant net pay is sent by NEFT after RazorpayX confirms
              the bank account. Validation requires RazorpayX Lite in live mode.
            </p>
          </div>
          <Badge variant="outline">
            {data?.writes_enabled
              ? `Writes on · ${data.environment}`
              : "Writes off"}
          </Badge>
        </div>
      </CardHeader>
      <CardContent className="space-y-3">
        {loadError && (
          <div className="flex flex-wrap items-center gap-2">
            <p role="alert" className="text-sm text-destructive">
              {loadError}
            </p>
            <Button
              type="button"
              variant="outline"
              disabled={busy}
              onClick={() => {
                setLoadError("");
                setRefresh(value => value + 1);
              }}
            >
              Retry loading payouts
            </Button>
          </div>
        )}
        {actionError && (
          <p className="text-sm text-destructive">{actionError}</p>
        )}
        {notice && <p className="text-sm">{notice}</p>}
        {requiresFreshRevision(data) && (
          <div className="flex flex-wrap items-center gap-2">
            <Button
              type="button"
              variant="outline"
              disabled={busy}
              onClick={onChanged}
            >
              Reload payroll review
            </Button>
            <p className="text-sm text-muted-foreground">
              Reloading refreshes Accounts preparation and clears unsaved
              changes.
            </p>
          </div>
        )}
        {data && !data.source_account_configured && (
          <p className="text-sm">
            Add the RazorpayX account number and API keys in Payment settings
            before checking accounts.
          </p>
        )}
        {data && data.lines.length === 0 && (
          <p className="text-sm">
            No approved India consultant lines on this run.
          </p>
        )}
        {data?.lines.map(line => {
          const payout = line.payout;
          const creditStatus = payout?.bank_credit_status;
          const blocked = line.blockers.length > 0;
          const resumesOriginal =
            data.environment === "test" &&
            payout?.original_submission_resumable === true;

          return (
            <div
              key={line.employment_id}
              className="rounded-md border p-3 space-y-2"
            >
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div>
                  <p className="font-medium">{line.name}</p>
                  <p className="text-sm text-muted-foreground">
                    {rupees(payout?.amount_minor ?? line.amount_minor)} ·{" "}
                    {line.account_mask || "No account"}
                  </p>
                </div>
                <Badge variant="outline">
                  {resumesOriginal
                    ? "Ready to resume in Test Mode"
                    : payout?.payout_status === "submission_unknown"
                    ? "Awaiting payout confirmation"
                    : payout
                    ? `${payout.validation_status} · ${payout.payout_status}`
                    : "Not checked"}
                </Badge>
              </div>
              {payout?.registered_name && (
                <p className="text-sm">
                  Bank registered name: {payout.registered_name}
                </p>
              )}
              {payout?.failure_code && !resumesOriginal && (
                <p className="text-sm text-destructive">
                  {issueLabel(payout.failure_code)}
                </p>
              )}
              {blocked && (
                <p className="text-sm text-destructive">
                  {line.blockers.map(code => issueLabel(code)).join(" ")}
                </p>
              )}
              {creditStatus && (
                <p className="text-sm" role="status">
                  {creditMessages[creditStatus]}
                </p>
              )}
              {data.permissions?.manage && (
                <div className="flex flex-wrap gap-2">
                  <Button
                    type="button"
                    variant="outline"
                    disabled={
                      busy ||
                      blocked ||
                      !data?.writes_enabled ||
                      data.environment !== "live" ||
                      !data?.revision_digest ||
                      (payout &&
                        payout.payout_status !== "unsent" &&
                        !payout.retryable)
                    }
                    onClick={() =>
                      perform(() =>
                        payrollApi.validateRazorpayAccount(runId, companyId, {
                          employment_id: line.employment_id,
                          expected_digest: data?.revision_digest,
                        })
                      )
                    }
                  >
                    Check account
                  </Button>
                  {payout?.name_match === "review" && (
                    <Button
                      type="button"
                      variant="outline"
                      disabled={busy}
                      onClick={() =>
                        perform(() =>
                          payrollApi.razorpayPayoutAction(
                            runId,
                            payout.id,
                            "confirm_name",
                            companyId,
                            { expected_digest: data?.revision_digest }
                          )
                        )
                      }
                    >
                      Confirm registered name
                    </Button>
                  )}
                  <Button
                    type="button"
                    disabled={
                      busy ||
                      blocked ||
                      !data?.writes_enabled ||
                      !data.revision_digest ||
                      !payout ||
                      payout.validation_status !== "active" ||
                      payout.name_match !== "matched" ||
                      (payout.payout_status !== "unsent" && !resumesOriginal)
                    }
                    onClick={() => {
                      if (!payout) return;

                      const amount = rupees(payout.amount_minor);
                      const consultant = `Consultant ${line.name}`;
                      const name = payout.registered_name || "unavailable";
                      const bank = `Bank registered name ${name}, account ${payout.account_mask}`;
                      const question = resumesOriginal
                        ? `Resume the existing ${amount} payout in RazorpayX Test Mode?`
                        : `Send ${amount} via RazorpayX?`;

                      const confirmation = [question, consultant, bank].join(
                        "\n"
                      );
                      if (!window.confirm(confirmation)) return;

                      void perform(() =>
                        payrollApi.razorpayPayoutAction(
                          runId,
                          payout.id,
                          "submit",
                          companyId,
                          {
                            expected_digest: data?.revision_digest,
                          }
                        )
                      );
                    }}
                  >
                    {resumesOriginal
                      ? "Resume in Test Mode"
                      : "Pay with RazorpayX"}
                  </Button>
                  {payout && (
                    <Button
                      type="button"
                      variant="outline"
                      disabled={busy}
                      onClick={() =>
                        perform(() =>
                          payrollApi.razorpayPayoutAction(
                            runId,
                            payout.id,
                            "refresh",
                            companyId,
                            {
                              expected_digest: data?.revision_digest,
                            }
                          )
                        )
                      }
                    >
                      Refresh
                    </Button>
                  )}
                </div>
              )}
              {data.permissions?.manage &&
                payout?.payout_status === "submission_unknown" &&
                !resumesOriginal &&
                data.revision_digest && (
                  <form
                    className="space-y-2 border-t pt-3"
                    onSubmit={event => {
                      event.preventDefault();
                      const providerPayoutId = new FormData(
                        event.currentTarget
                      ).get("provider_payout_id");

                      void perform(() =>
                        payrollApi.razorpayPayoutAction(
                          runId,
                          payout.id,
                          "match_payout",
                          companyId,
                          {
                            payload: {
                              expected_digest: data.revision_digest,
                              provider_payout_id: providerPayoutId,
                            },
                          }
                        )
                      );
                    }}
                  >
                    <Label htmlFor={`razorpay-readback-${payout.id}`}>
                      Existing RazorpayX payout ID
                    </Label>
                    <Input
                      id={`razorpay-readback-${payout.id}`}
                      name="provider_payout_id"
                      pattern="pout_[A-Za-z0-9]{1,80}"
                      maxLength={85}
                      required
                    />
                    <p className="text-sm text-muted-foreground">
                      Use the ID from your RazorpayX dashboard. Matching an
                      existing payout sends no payment.
                    </p>
                    <Button type="submit" variant="outline" disabled={busy}>
                      Match existing payout
                    </Button>
                  </form>
                )}
              {payout &&
                data.permissions?.record_credit &&
                data.revision_digest &&
                ((creditStatus === "awaiting_confirmation" &&
                  data.environment !== "test") ||
                  creditStatus === "settlement_review") && (
                  <BankCreditForm
                    busy={busy}
                    record={async credit => {
                      const review = await perform(() =>
                        payrollApi.razorpayPayoutAction(
                          runId,
                          payout.id,
                          "record_credit",
                          companyId,
                          {
                            razorpay_credit: {
                              expected_digest: data.revision_digest,
                              ...credit,
                            },
                          }
                        )
                      );

                      const updatedPayout = review?.lines.find(
                        candidate => candidate.payout?.id === payout.id
                      )?.payout;

                      return updatedPayout?.bank_credit_status === "confirmed";
                    }}
                  >
                    Match the bank statement to this payout and enter the full
                    amount credited.
                  </BankCreditForm>
                )}
              {payout?.bank_credit_recorded && (
                <>
                  <Button
                    type="button"
                    variant="outline"
                    aria-expanded={documentsPayoutId === payout.id}
                    onClick={() =>
                      setDocumentsPayoutId(current =>
                        current === payout.id ? undefined : payout.id
                      )
                    }
                  >
                    {documentsPayoutId === payout.id
                      ? "Hide NEFT documents"
                      : "View NEFT documents"}
                  </Button>
                  {documentsPayoutId === payout.id && (
                    <RemittanceDocuments razorpayPayoutId={String(payout.id)} />
                  )}
                </>
              )}
              {payout &&
                data.revision_digest &&
                ((data.permissions?.record_credit &&
                  ["submission_unknown", "failed", "reversed"].includes(
                    payout.payout_status
                  )) ||
                  (data.permissions?.authorize_replacement &&
                    payout.payout_status === "reversed")) && (
                  <>
                    <Button
                      type="button"
                      variant="outline"
                      aria-expanded={evidencePayoutId === payout.id}
                      onClick={() =>
                        setEvidencePayoutId(current =>
                          current === payout.id ? undefined : payout.id
                        )
                      }
                    >
                      Recovery evidence
                    </Button>
                    {evidencePayoutId === payout.id &&
                      (data.permissions?.record_credit ? (
                        <RecoveryEvidence
                          key={data.revision_digest}
                          companyId={companyId}
                          runId={runId}
                          payoutId={payout.id}
                          revisionDigest={data.revision_digest}
                        />
                      ) : (
                        <ReplacementApproval
                          key={data.revision_digest}
                          companyId={companyId}
                          runId={runId}
                          payoutId={payout.id}
                          revisionDigest={data.revision_digest}
                        />
                      ))}
                  </>
                )}
            </div>
          );
        })}
      </CardContent>
    </Card>
  );
};

export default RazorpaySalaryPanel;
