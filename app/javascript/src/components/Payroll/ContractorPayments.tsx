import React, { useEffect, useState } from "react";

import { ContractorPayments as Review, payrollApi } from "./api";
import { exactAmount } from "./amount";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { Card, CardContent, CardHeader } from "../ui/card";
import { Input } from "../ui/input";
import { Label } from "../ui/label";

const fieldClass =
  "h-10 w-full rounded-md border border-border bg-background px-3 text-sm";

const purposes = [
  ["professional-services", "Professional services"],
  ["technical-services", "Technical services"],
  ["commission", "Commission or brokerage"],
  ["interest", "Interest"],
  ["contractor-ind", "Contractor, resident individual or HUF"],
  ["contractor-other", "Contractor, others"],
  ["rent-land", "Rent of land, building, furniture, or fittings"],
  ["rent-plan", "Rent of plant and machinery"],
  ["reimb-no-tds", "Reimbursement, no TDS"],
] as const;

const messages: Record<string, string> = {
  razorpay_payroll_writes_disabled:
    "Contractor payments stay off until payroll writes are enabled for live mode.",
  razorpay_payroll_not_configured:
    "Save the RazorpayX Payroll API id and key in Payment settings.",
  razorpay_payroll_not_sent:
    "Miru could not reach RazorpayX Payroll before sending. Try creating the payment again.",
  consultant_required:
    "Choose a Miru consultant who already exists in RazorpayX Payroll.",
  contractor_email_missing: "This consultant needs an email address.",
  invalid_amount: "Enter an amount in rupees, with at most two decimal places.",
  invalid_tax: "Enter the tax in rupees, with at most two decimal places.",
  invalid_purpose: "Choose a payment purpose.",
  invalid_execute_on:
    "Choose the date RazorpayX Payroll should execute the payment.",
  submission_outcome_unknown:
    "RazorpayX Payroll has not confirmed the last payment. Refresh before creating another.",
  already_paid: "This payment is already paid, so it was not deleted.",
  payment_not_found: "This payment is no longer pending.",
  payroll_amount_changed:
    "RazorpayX Payroll returned a different amount. The local payment was left unchanged.",
  payroll_response_invalid:
    "RazorpayX Payroll returned a response Miru could not use.",
};

const messageFrom = (error: unknown): string => {
  const response = (
    error as { response?: { data?: { codes?: string[]; errors?: string } } }
  ).response;
  const code = response?.data?.codes?.[0];

  if (code && messages[code]) return messages[code];

  if (
    typeof response?.data?.errors === "string" &&
    response.data.errors !== "This action is blocked"
  ) {
    return response.data.errors;
  }

  return "The contractor payment could not be completed. Refresh and try again.";
};

const ContractorPaymentsPanel = ({ companyId }: { companyId: string }) => {
  const [data, setData] = useState<Review | null>(null);
  const [loadError, setLoadError] = useState("");
  const [notice, setNotice] = useState("");
  const [busy, setBusy] = useState(false);
  const [employmentId, setEmploymentId] = useState("");
  const [purpose, setPurpose] = useState("professional-services");
  const [amount, setAmount] = useState("");
  const [tax, setTax] = useState("0");
  const [executeOn, setExecuteOn] = useState("");
  const [remarks, setRemarks] = useState("");

  useEffect(() => {
    const controller = new window.AbortController();
    payrollApi
      .contractorPayments(companyId, controller.signal)
      .then(response => {
        setData(response.data.contractor_payments);
        setLoadError("");
      })
      .catch(error => {
        if (controller.signal.aborted) return;
        setLoadError(messageFrom(error));
      });

    return () => controller.abort();
  }, [companyId]);

  const run = async (
    action: () => Promise<{ data: { contractor_payments: Review } }>,
    success: string
  ) => {
    setBusy(true);
    setNotice("");
    try {
      const response = await action();
      setData(response.data.contractor_payments);
      setNotice(success);
    } catch (error) {
      const response = (
        error as { response?: { data?: { contractor_payments?: Review } } }
      ).response;
      if (response?.data?.contractor_payments) {
        setData(response.data.contractor_payments);
      }
      setNotice(messageFrom(error));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Card role="region" aria-label="Contractor payments">
      <CardHeader>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 className="text-lg font-semibold">Contractor payments</h2>
            <p className="text-sm text-muted-foreground">
              Pay a consultant who already exists in RazorpayX Payroll. This
              does not add or remove the person, and it is separate from salary
              NEFT.
            </p>
          </div>
          {data && (
            <Badge variant="outline">
              {data.writes_enabled ? "Writes on · live" : "Writes off"}
            </Badge>
          )}
        </div>
      </CardHeader>
      <CardContent className="space-y-4">
        {!data && !loadError && (
          <p role="status" className="text-sm text-muted-foreground">
            Loading contractor payments…
          </p>
        )}
        {loadError && (
          <p role="alert" className="text-sm text-destructive">
            {loadError}
          </p>
        )}
        {notice && (
          <p role="status" className="text-sm">
            {notice}
          </p>
        )}
        {data && !data.credentials_configured && (
          <p className="text-sm text-muted-foreground">
            Add the RazorpayX Payroll API id and key in Payment settings before
            creating a payment.
          </p>
        )}
        {data && (
          <form
            className="grid gap-3 md:grid-cols-2"
            onSubmit={event => {
              event.preventDefault();
              const consultant = data.consultants.find(
                person => String(person.id) === employmentId
              );

              const confirmation = `Create a RazorpayX Payroll payment?\n${
                consultant?.name || "Consultant"
              }\nINR ${amount} plus tax ${tax} on ${executeOn}`;
              if (!window.confirm(confirmation)) return;
              run(
                () =>
                  payrollApi.createContractorPayment(companyId, {
                    employment_id: employmentId,
                    purpose,
                    amount,
                    tax,
                    execute_on: executeOn,
                    remarks,
                  }),
                "Contractor payment sent to RazorpayX Payroll."
              );
            }}
          >
            <div className="space-y-1">
              <Label htmlFor="contractor-payment-person">Consultant</Label>
              <select
                required
                className={fieldClass}
                id="contractor-payment-person"
                value={employmentId}
                onChange={event => setEmploymentId(event.target.value)}
              >
                <option value="">Choose</option>
                {data.consultants.map(person => (
                  <option key={person.id} value={person.id}>
                    {person.name} · {person.email}
                  </option>
                ))}
              </select>
            </div>
            <div className="space-y-1">
              <Label htmlFor="contractor-payment-purpose">Purpose</Label>
              <select
                required
                className={fieldClass}
                id="contractor-payment-purpose"
                value={purpose}
                onChange={event => setPurpose(event.target.value)}
              >
                {purposes.map(([value, label]) => (
                  <option key={value} value={value}>
                    {label}
                  </option>
                ))}
              </select>
            </div>
            <div className="space-y-1">
              <Label htmlFor="contractor-payment-amount">Amount (INR)</Label>
              <Input
                required
                id="contractor-payment-amount"
                inputMode="decimal"
                value={amount}
                onChange={event => setAmount(event.target.value)}
              />
            </div>
            <div className="space-y-1">
              <Label htmlFor="contractor-payment-tax">Tax (INR)</Label>
              <Input
                required
                id="contractor-payment-tax"
                inputMode="decimal"
                value={tax}
                onChange={event => setTax(event.target.value)}
              />
            </div>
            <div className="space-y-1">
              <Label htmlFor="contractor-payment-date">Execute on</Label>
              <Input
                required
                id="contractor-payment-date"
                type="date"
                value={executeOn}
                onChange={event => setExecuteOn(event.target.value)}
              />
            </div>
            <div className="space-y-1">
              <Label htmlFor="contractor-payment-remarks">Remarks</Label>
              <Input
                id="contractor-payment-remarks"
                value={remarks}
                onChange={event => setRemarks(event.target.value)}
              />
            </div>
            <div className="md:col-span-2 flex flex-wrap gap-2">
              <Button disabled={busy || !data.writes_enabled} type="submit">
                Create payment
              </Button>
              <Button
                disabled={busy || !data.writes_enabled}
                type="button"
                variant="outline"
                onClick={() =>
                  run(
                    () => payrollApi.syncContractorPayments(companyId),
                    "Contractor payment status refreshed."
                  )
                }
              >
                Refresh status
              </Button>
            </div>
          </form>
        )}
        {data?.payments.length ? (
          <ul className="space-y-3">
            {data.payments.map(payment => (
              <li
                className="rounded-md border border-border p-3"
                key={payment.id}
              >
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <p className="text-sm font-medium">
                    {payment.name} · {payment.purpose}
                  </p>
                  <Badge variant="outline">{payment.status}</Badge>
                </div>
                <p className="mt-1 text-sm text-muted-foreground">
                  {exactAmount(String(payment.amount_minor), "INR")} plus tax{" "}
                  {exactAmount(String(payment.tax_minor), "INR")} on{" "}
                  {payment.execute_on}
                  {payment.provider_payment_id
                    ? ` · payment ${payment.provider_payment_id}`
                    : ""}
                </p>
                {payment.failure_message && (
                  <p className="mt-1 text-sm text-destructive">
                    {payment.failure_message}
                  </p>
                )}
                {payment.status === "pending" && (
                  <Button
                    className="mt-2"
                    disabled={busy}
                    type="button"
                    variant="outline"
                    onClick={() => {
                      if (
                        !window.confirm(
                          `Delete the pending payment for ${payment.name}?`
                        )
                      ) {
                        return;
                      }

                      run(
                        () =>
                          payrollApi.deleteContractorPayment(
                            companyId,
                            payment.id
                          ),
                        "Pending contractor payment deleted."
                      );
                    }}
                  >
                    Delete pending payment
                  </Button>
                )}
              </li>
            ))}
          </ul>
        ) : (
          data && (
            <p className="text-sm text-muted-foreground">
              No contractor payments have been recorded.
            </p>
          )
        )}
      </CardContent>
    </Card>
  );
};

export default ContractorPaymentsPanel;
