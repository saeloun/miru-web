import React, { useEffect, useState } from "react";

import { Button } from "components/ui/button";
import { Input } from "components/ui/input";
import { Label } from "components/ui/label";
import { useUserContext } from "context/UserContext";
import { Link, useLocation, useParams } from "react-router-dom";
import { hasEmployeeRecordsAccess } from "../../../lib/employeeRecordsAccess";

import { downloadAttachment, employeeRecordsApi, errorMessage } from "./api";
import { Fact, Field, Section, text } from "./Fields";
import Reports from "./Reports";
import { ArchiveList } from "../../SignedDocuments";
import { InvoiceAuthorizationPanel } from "../InvoiceAuthorization";

const bankFields = [
  "bank_account_name",
  "bank_name",
  "bank_branch",
  "bank_country",
  "bank_account_currency",
  "bank_account_number",
  "bank_routing_number",
  "bank_account_type",
  "bank_ifsc",
  "bank_swift",
];

const contactFields = ["emergency_contact_name", "emergency_contact_phone"];
const salaryFields = [
  "salary_amount",
  "salary_currency",
  "salary_frequency",
  "salary_effective_on",
];

const paymentDefaults = {
  paid_on: "",
  amount: "",
  currency: "INR",
  reference: "",
  note: "",
};

/** Edits permitted private records with independent bank-account confirmation. */
const Records = ({ companyId, companyName, userId, self }) => {
  const [controller] = useState(() => new window.AbortController());
  const [record, setRecord] = useState(null);
  const [details, setDetails] = useState<any>({});
  const [bankConfirmation, setBankConfirmation] = useState("");
  const [bankConfirmationBlurred, setBankConfirmationBlurred] = useState(false);
  const [ledger, setLedger] = useState(null);
  const [payment, setPayment] = useState(paymentDefaults);
  const [editing, setEditing] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const identity = { company_id: companyId, user_id: userId };
  const signal = controller.signal;

  const loadRecord = async () => {
    const response = await employeeRecordsApi.record(userId, signal);
    if (signal.aborted) return;
    const result = response.data.employee_record;
    if (
      String(result.company_id) !== companyId ||
      String(result.user.id) !== userId
    ) {
      throw new Error("workspace");
    }
    setRecord(result);
    setDetails(result.private_details);
    setBankConfirmation("");
  };

  const loadPayments = async (page = 1) => {
    const response = await employeeRecordsApi.payments(userId, page, signal);
    if (signal.aborted) return;

    if (String(response.data.company_id) !== companyId) {
      throw new Error("workspace");
    }
    setLedger(response.data);
  };

  const perform = async action => {
    setBusy(true);
    setError("");
    setNotice("");
    try {
      await action();
    } catch (failure) {
      if (!signal.aborted) {
        setError((await errorMessage(failure)) || text("failed"));
      }
    } finally {
      if (!signal.aborted) setBusy(false);
    }
  };

  useEffect(() => {
    perform(() => Promise.all([loadRecord(), loadPayments()]));

    return () => controller.abort();
  }, []);

  const change = (key, value) => {
    if (key === "bank_account_number") {
      setBankConfirmation("");
      setBankConfirmationBlurred(false);
    }
    setDetails(previous => ({ ...previous, [key]: value }));
  };

  const bankNeedsConfirmation =
    !!details.bank_account_number &&
    details.bank_account_number !== record?.private_details.bank_account_number;
  const bankMatches = details.bank_account_number === bankConfirmation;
  const showBankMismatch =
    bankConfirmationBlurred && !!bankConfirmation && !bankMatches;
  const family = details.family_members || [];
  const changeFamily = (index, key, value) =>
    change(
      "family_members",
      family.map((member, position) =>
        position === index ? { ...member, [key]: value } : member
      )
    );

  const save = event => {
    event.preventDefault();
    if (bankNeedsConfirmation && !bankMatches) {
      setError("Bank account numbers must match.");

      return;
    }

    const keys = [
      ...bankFields,
      ...contactFields,
      "family_members",
      ...(record.can_manage ? salaryFields : []),
    ];

    const changed = Object.fromEntries(
      keys
        .filter(
          key =>
            JSON.stringify(details[key]) !==
            JSON.stringify(record.private_details[key])
        )
        .map(key => [key, details[key]])
    );

    perform(async () => {
      await employeeRecordsApi.save(
        identity,
        changed,
        signal,
        bankNeedsConfirmation ? bankConfirmation : undefined
      );
      await loadRecord();
      if (!signal.aborted) {
        setBankConfirmation("");
        setBankConfirmationBlurred(false);
        setEditing(false);
        setNotice(text("saved"));
      }
    });
  };

  return (
    <div
      className="mx-auto w-full min-w-0 max-w-4xl space-y-6 p-3 text-foreground sm:p-6"
      data-testid="employee-records"
    >
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h1 className="text-2xl font-semibold">{text("title")}</h1>
        <Link
          className="text-sm text-primary underline"
          to={self ? "/settings/profile" : `/team/${userId}`}
        >
          {text("backProfile")}
        </Link>
      </div>
      {error && (
        <p
          className="break-words rounded-md border border-destructive p-3 text-sm text-destructive"
          role="alert"
        >
          {error}
        </p>
      )}
      {notice && <p role="status">{notice}</p>}
      {!record ? (
        !error && <p role="status">{text("loading")}</p>
      ) : (
        <>
          <Section title={text("personalEmployment")}>
            <p className="font-medium">
              {record.user.first_name} {record.user.last_name}
            </p>
            <dl className="grid gap-4 sm:grid-cols-2">
              {["date_of_birth", "personal_email_id", "phone"].map(key => (
                <Fact key={key} label={text(key)}>
                  {record.user[key]}
                </Fact>
              ))}
              <Fact label={text("linkedin")}>
                {record.user.social_accounts?.linkedin_url}
              </Fact>
              <Fact label={text("github")}>
                {record.user.social_accounts?.github_url}
              </Fact>
              {[
                "employee_id",
                "designation",
                "joined_at",
                "employment_type",
              ].map(key => (
                <Fact key={key} label={text(key)}>
                  {record.employment[key]}
                </Fact>
              ))}
              <Fact label={text("address")}>
                {record.user.addresses?.map(address => (
                  <p key={address.id}>
                    {[
                      address.address_type,
                      address.address_line_1,
                      address.address_line_2,
                      address.city,
                      address.state,
                      address.country,
                      address.pin,
                    ]
                      .filter(Boolean)
                      .join(", ")}
                  </p>
                ))}
              </Fact>
            </dl>
            {self && (
              <Link
                className="inline-block text-sm text-primary underline"
                to="/settings/profile/edit"
              >
                {text("editContact")}
              </Link>
            )}
          </Section>
          {record.can_view_invoice_authorization && (
            <InvoiceAuthorizationPanel
              companyId={companyId}
              companyName={companyName}
              userId={userId}
            />
          )}
          <Section title={text("privateDetails")}>
            {!editing ? (
              <>
                <dl className="grid gap-4 sm:grid-cols-2">
                  {[...contactFields, ...bankFields].map(key => (
                    <Fact key={key} label={text(key)}>
                      {key === "bank_account_number" && details[key]
                        ? `${"•".repeat(
                            Math.max(4, details[key].length - 4)
                          )}${details[key].slice(-4)}`
                        : key === "bank_country"
                        ? record.bank_countries?.[details[key]] || details[key]
                        : details[key]}
                    </Fact>
                  ))}
                </dl>
                <h3 className="font-medium">{text("family")}</h3>
                {family.length === 0 ? (
                  <p className="text-sm text-muted-foreground">
                    {text("noFamily")}
                  </p>
                ) : (
                  <ul className="space-y-2">
                    {family.map((member, index) => (
                      <li className="break-words text-sm" key={index}>
                        {[
                          member.name,
                          member.date_of_birth,
                          member.gender,
                          member.relationship,
                        ]
                          .filter(Boolean)
                          .join(" · ")}
                      </li>
                    ))}
                  </ul>
                )}
                <Button
                  disabled={busy}
                  type="button"
                  variant="outline"
                  onClick={() => {
                    setBankConfirmation("");
                    setBankConfirmationBlurred(false);
                    setEditing(true);
                    setError("");
                    setNotice("");
                  }}
                >
                  {text("editRecords")}
                </Button>
              </>
            ) : (
              <form className="space-y-5" onSubmit={save}>
                <div className="grid gap-4 sm:grid-cols-2">
                  {[...contactFields, ...bankFields].map(key => (
                    <Field
                      key={key}
                      maxLength={key === "emergency_contact_phone" ? 50 : 200}
                      name={key}
                      options={
                        key === "bank_country"
                          ? record.bank_countries || {}
                          : key === "bank_account_type"
                          ? { checking: "Checking", savings: "Savings" }
                          : null
                      }
                      value={details[key]}
                      onChange={value =>
                        change(
                          key,
                          key === "bank_account_currency"
                            ? value.toUpperCase()
                            : value
                        )
                      }
                      {...(key === "bank_account_number"
                        ? {
                            pattern: "[0-9]{1,34}",
                            inputMode: "numeric",
                            maxLength: 34,
                          }
                        : key === "bank_account_currency"
                        ? { pattern: "[A-Z]{3}", maxLength: 3 }
                        : key === "bank_routing_number"
                        ? {
                            pattern: "[0-9]{9}",
                            inputMode: "numeric",
                            maxLength: 9,
                          }
                        : key === "bank_ifsc"
                        ? { pattern: "[A-Z]{4}0[A-Z0-9]{6}" }
                        : key === "bank_swift"
                        ? { pattern: "[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?" }
                        : {})}
                    />
                  ))}
                  {bankNeedsConfirmation && (
                    <div className="min-w-0 space-y-2">
                      <Field
                        aria-describedby={`bank-confirmation-help${
                          showBankMismatch ? " bank-confirmation-error" : ""
                        }`}
                        aria-invalid={showBankMismatch || undefined}
                        autoComplete="off"
                        inputMode="numeric"
                        label="Confirm bank account number"
                        maxLength={34}
                        name="bank_account_number_confirmation"
                        pattern="[0-9]{1,34}"
                        required
                        type="password"
                        value={bankConfirmation}
                        onBlur={() => setBankConfirmationBlurred(true)}
                        onChange={value => {
                          setBankConfirmation(value);
                          setBankConfirmationBlurred(false);
                        }}
                      />
                      <p
                        className="text-sm text-muted-foreground"
                        id="bank-confirmation-help"
                      >
                        Enter the account number again to confirm.
                      </p>
                      {showBankMismatch && (
                        <p
                          className="text-sm text-destructive"
                          id="bank-confirmation-error"
                          role="alert"
                        >
                          Bank account numbers must match.
                        </p>
                      )}
                    </div>
                  )}
                </div>
                <fieldset className="space-y-3">
                  <legend className="font-medium">{text("family")}</legend>
                  {family.map((member, index) => (
                    <fieldset
                      className="space-y-3 rounded-md border border-border p-3"
                      key={index}
                    >
                      <legend className="text-sm font-medium">
                        {text("familyMember", { number: index + 1 })}
                      </legend>
                      <div className="grid gap-3 sm:grid-cols-2">
                        {[
                          "name",
                          "date_of_birth",
                          "gender",
                          "relationship",
                        ].map(key => (
                          <Field
                            key={key}
                            label={text(`family_${key}`)}
                            maxLength={key === "name" ? 200 : 50}
                            name={`family_${index}_${key}`}
                            required={key === "name"}
                            type={key === "date_of_birth" ? "date" : "text"}
                            value={member[key]}
                            onChange={value => changeFamily(index, key, value)}
                          />
                        ))}
                      </div>
                      <Button
                        disabled={busy}
                        type="button"
                        variant="outline"
                        onClick={() =>
                          change(
                            "family_members",
                            family.filter((_, position) => position !== index)
                          )
                        }
                      >
                        {text("removeFamily", { number: index + 1 })}
                      </Button>
                    </fieldset>
                  ))}
                  <Button
                    disabled={busy || family.length >= 20}
                    type="button"
                    variant="outline"
                    onClick={() =>
                      change("family_members", [
                        ...family,
                        {
                          name: "",
                          date_of_birth: "",
                          gender: "",
                          relationship: "",
                        },
                      ])
                    }
                  >
                    {text("addFamily")}
                  </Button>
                </fieldset>
                {record.can_manage && (
                  <fieldset className="grid gap-4 sm:grid-cols-2">
                    <legend className="mb-3 font-medium">
                      {text("salarySettings")}
                    </legend>
                    {salaryFields
                      .filter(key => key !== "salary_frequency")
                      .map(key => (
                        <Field
                          key={key}
                          name={key}
                          type={key === "salary_effective_on" ? "date" : "text"}
                          value={details[key]}
                          onChange={value => change(key, value)}
                          {...(key === "salary_amount"
                            ? {
                                inputMode: "decimal",
                                pattern: "[0-9]{1,10}(\\.[0-9]{1,2})?",
                              }
                            : key === "salary_currency"
                            ? { pattern: "[A-Z]{3}", maxLength: 3 }
                            : {})}
                        />
                      ))}
                    <div className="space-y-2">
                      <Label htmlFor="salary_frequency">
                        {text("salary_frequency")}
                      </Label>
                      <select
                        className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm focus-visible:ring-2 focus-visible:ring-ring"
                        id="salary_frequency"
                        value={details.salary_frequency || ""}
                        onChange={event =>
                          change("salary_frequency", event.target.value)
                        }
                      >
                        <option value="">{text("empty")}</option>
                        <option value="monthly">{text("monthly")}</option>
                        <option value="annual">{text("annual")}</option>
                      </select>
                    </div>
                  </fieldset>
                )}
                <div className="flex flex-wrap gap-2">
                  <Button
                    disabled={busy || (bankNeedsConfirmation && !bankMatches)}
                    type="submit"
                  >
                    {text("saveRecords")}
                  </Button>
                  <Button
                    disabled={busy}
                    type="button"
                    variant="outline"
                    onClick={() => {
                      setDetails(record.private_details);
                      setBankConfirmation("");
                      setBankConfirmationBlurred(false);
                      setEditing(false);
                      setError("");
                    }}
                  >
                    {text("cancel")}
                  </Button>
                </div>
              </form>
            )}
          </Section>
          <Section title={text("salary")}>
            <p className="text-sm text-muted-foreground">
              {text("salaryHelp")}
            </p>
            {record.compensation_history_requires_review && (
              <p className="text-sm text-muted-foreground" role="status">
                {text("salaryHistoryNeedsReview")}
                {record.can_manage &&
                  (editing ? (
                    <span className="ml-2">
                      {text("salaryHistoryEditingHelp")}
                    </span>
                  ) : (
                    <a
                      className="ml-2 text-primary underline"
                      href={`/employee-records/${record.employment.id}/salary-history?company_id=${record.company_id}`}
                    >
                      {text("reviewSalaryHistory")}
                    </a>
                  ))}
              </p>
            )}
            <dl className="grid gap-4 tabular-nums sm:grid-cols-2">
              {salaryFields.map(key => (
                <Fact key={key} label={text(key)}>
                  {record.current_salary?.[key]}
                </Fact>
              ))}
            </dl>
          </Section>
          <Section title={text("documents")}>
            <p className="text-sm text-muted-foreground">
              {text("documentHelp")}
            </p>
            {editing && (
              <p className="text-sm text-muted-foreground" role="status">
                {text("documentsEditingHelp")}
              </p>
            )}
            {["pan", "contract"].map(kind => (
              <div className="space-y-3" key={kind}>
                <h3 className="font-medium">{text(kind)}</h3>
                {(kind === "pan" || record.can_manage) && (
                  <div className="space-y-2">
                    <Label htmlFor={`upload_${kind}`}>
                      {text("upload", { kind: text(kind) })}
                    </Label>
                    <Input
                      accept="application/pdf,image/jpeg,image/png"
                      disabled={busy || editing}
                      id={`upload_${kind}`}
                      type="file"
                      onChange={event => {
                        const file = event.target.files?.[0];
                        event.target.value = "";
                        if (!file || editing || busy) return;
                        setError("");
                        if (
                          file.size > 5 * 1024 * 1024 ||
                          ![
                            "application/pdf",
                            "image/jpeg",
                            "image/png",
                          ].includes(file.type)
                        ) {
                          setError(text("invalidDocument"));

                          return;
                        }

                        perform(async () => {
                          await employeeRecordsApi.upload(
                            identity,
                            kind,
                            file,
                            signal
                          );
                          await loadRecord();
                          if (!signal.aborted) setNotice(text("uploaded"));
                        });
                      }}
                    />
                  </div>
                )}
                {record.documents[kind].length === 0 ? (
                  <p className="text-sm text-muted-foreground">
                    {text("noDocuments")}
                  </p>
                ) : (
                  <ul className="space-y-2">
                    {record.documents[kind].map(document => (
                      <li className="min-w-0" key={document.id}>
                        <Button
                          className="h-auto min-h-10 max-w-full whitespace-normal break-all text-left"
                          disabled={busy}
                          type="button"
                          variant="outline"
                          onClick={() =>
                            perform(() =>
                              downloadAttachment(
                                `/employee_records/documents/${document.id}`,
                                document.filename,
                                signal,
                                { user_id: userId, kind }
                              )
                            )
                          }
                        >
                          {text("downloadDocument", {
                            filename: document.filename,
                          })}
                        </Button>
                        <p className="mt-1 text-xs text-muted-foreground">
                          {document.created_at.slice(0, 10)}
                        </p>
                      </li>
                    ))}
                  </ul>
                )}
              </div>
            ))}
          </Section>
          <Section title="Signed documents">
            <ArchiveList
              key={`${companyId}:${userId}`}
              companyId={companyId}
              userId={userId}
            />
          </Section>
          <Section title={text("payments")}>
            <p className="text-sm text-muted-foreground">
              {text("paymentHelp")}
            </p>
            {!ledger ? (
              <p role="status">{text("loading")}</p>
            ) : (
              <>
                {ledger.employee_payments.length === 0 ? (
                  <p>{text("noPayments")}</p>
                ) : (
                  <ul className="space-y-3">
                    {ledger.employee_payments.map(entry => (
                      <li
                        className="space-y-1 rounded-md border border-border p-3 text-sm"
                        key={entry.id}
                      >
                        <p className="font-medium tabular-nums">
                          {entry.paid_on} · {entry.currency} {entry.amount}
                        </p>
                        <p className="break-all">{entry.reference}</p>
                        {entry.note && (
                          <p className="break-words [overflow-wrap:anywhere]">
                            {entry.note}
                          </p>
                        )}
                      </li>
                    ))}
                  </ul>
                )}
                <div className="flex flex-wrap items-center gap-3">
                  <Button
                    disabled={busy || ledger.pagination.page <= 1}
                    type="button"
                    variant="outline"
                    onClick={() =>
                      perform(() => loadPayments(ledger.pagination.page - 1))
                    }
                  >
                    {text("previous")}
                  </Button>
                  <span className="text-sm">
                    {text("page", { number: ledger.pagination.page })}
                  </span>
                  <Button
                    disabled={busy || !ledger.pagination.has_more}
                    type="button"
                    variant="outline"
                    onClick={() =>
                      perform(() => loadPayments(ledger.pagination.page + 1))
                    }
                  >
                    {text("next")}
                  </Button>
                </div>
              </>
            )}
            {record.can_manage && (
              <form
                className="space-y-4 border-t border-border pt-4"
                onSubmit={event => {
                  event.preventDefault();
                  perform(async () => {
                    await employeeRecordsApi.pay(identity, payment, signal);
                    await loadPayments();
                    if (!signal.aborted) {
                      setPayment(paymentDefaults);
                      setNotice(text("paymentSaved"));
                    }
                  });
                }}
              >
                <h3 className="font-medium">{text("recordPayment")}</h3>
                <div className="grid gap-4 sm:grid-cols-2">
                  {Object.keys(paymentDefaults).map(key => (
                    <Field
                      key={key}
                      label={text(`payment_${key}`)}
                      maxLength={
                        key === "note" ? 2000 : key === "currency" ? 3 : 200
                      }
                      name={`payment_${key}`}
                      required={key !== "note"}
                      type={key === "paid_on" ? "date" : "text"}
                      value={payment[key]}
                      onChange={value =>
                        setPayment(previous => ({ ...previous, [key]: value }))
                      }
                      {...(key === "amount"
                        ? {
                            inputMode: "decimal",
                            pattern: "[0-9]{1,10}(\\.[0-9]{1,2})?",
                          }
                        : key === "currency"
                        ? { pattern: "[A-Z]{3}" }
                        : {})}
                    />
                  ))}
                </div>
                <Button disabled={busy} type="submit">
                  {text("savePayment")}
                </Button>
              </form>
            )}
          </Section>
          {record.can_manage && <Reports companyId={companyId} />}
        </>
      )}
    </div>
  );
};

const EmployeeRecords = () => {
  const { company, user, companyRole } = useUserContext();
  const { memberId } = useParams();
  const location = useLocation();
  const userId = location.pathname.startsWith("/team/") ? memberId : user?.id;
  const linkedCompany = new URLSearchParams(location.search).get("company_id");
  if (
    !hasEmployeeRecordsAccess(company, user, companyRole, userId) ||
    (linkedCompany !== null && linkedCompany !== String(company?.id))
  ) {
    return (
      <p className="p-6 text-sm" role="alert">
        {text("unavailable")}
      </p>
    );
  }

  return (
    <Records
      companyId={String(company.id)}
      companyName={company.name}
      key={`${company.id}:${user.id}:${userId}:${companyRole}:${location.search}`}
      self={String(userId) === String(user.id)}
      userId={String(userId)}
    />
  );
};

export default EmployeeRecords;
