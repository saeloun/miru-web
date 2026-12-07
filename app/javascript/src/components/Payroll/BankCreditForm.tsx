import React, { useId, useState } from "react";

import { Button } from "../ui/button";
import { Input } from "../ui/input";
import { Label } from "../ui/label";

type BankCreditEvidence = {
  amount: string;
  credited_on: string;
  reference: string;
};

export default function BankCreditForm({
  busy,
  children,
  record,
}: {
  busy: boolean;
  children: React.ReactNode;
  record: (credit: BankCreditEvidence) => Promise<boolean>;
}) {
  const id = useId();
  const [amount, setAmount] = useState("");
  const [date, setDate] = useState("");
  const [reference, setReference] = useState("");

  return (
    <form
      className="grid gap-3 sm:grid-cols-2"
      onSubmit={async event => {
        event.preventDefault();
        if (await record({ amount, credited_on: date, reference })) {
          setAmount("");
          setReference("");
        }
      }}
    >
      <p className="text-sm text-muted-foreground sm:col-span-2">{children}</p>
      <div className="space-y-1">
        <Label htmlFor={`${id}-credit`}>Actual INR credit</Label>
        <Input
          id={`${id}-credit`}
          inputMode="decimal"
          pattern="[0-9]+(\.[0-9]{1,2})?"
          required
          value={amount}
          onChange={event => setAmount(event.target.value)}
        />
      </div>
      <div className="space-y-1">
        <Label htmlFor={`${id}-date`}>Credit date</Label>
        <Input
          id={`${id}-date`}
          type="date"
          required
          value={date}
          onChange={event => setDate(event.target.value)}
        />
      </div>
      <div className="space-y-1 sm:col-span-2">
        <Label htmlFor={`${id}-reference`}>Bank transaction reference</Label>
        <Input
          id={`${id}-reference`}
          autoComplete="off"
          required
          maxLength={200}
          value={reference}
          onChange={event => setReference(event.target.value)}
        />
      </div>
      <Button className="sm:col-span-2 sm:justify-self-start" disabled={busy}>
        Record confirmed credit
      </Button>
    </form>
  );
}
