import React from "react";
import { Button } from "../ui/button";
import { Input } from "../ui/input";
import { Label } from "../ui/label";
import { authenticationLabels, type Field, type Recipient } from "./types";

export default function Recipients({
  recipients,
  fields,
  change,
  editable,
  clientSignatory,
  consultantSignatory,
}: {
  recipients: Recipient[];
  fields: Field[];
  change: (value: Recipient[]) => void;
  editable: boolean;
  clientSignatory?: Pick<Recipient, "name" | "email">;
  consultantSignatory?: Pick<Recipient, "name" | "email">;
}) {
  const update = (id: string, patch: Partial<Recipient>) =>
    change(
      recipients.map(person =>
        person.id === id ? { ...person, ...patch } : person
      )
    );
  const full = recipients.length >= 20;
  const add = (person = { name: "", email: "" }) =>
    change([
      ...recipients,
      {
        id: window.crypto.randomUUID(),
        ...person,
        role: "signer",
        authentication: "email_code",
      },
    ]);

  const linkedSignatory = consultantSignatory ?? clientSignatory;
  const signatoryAlreadyAdded =
    linkedSignatory &&
    recipients.some(
      person =>
        person.email.trim().toLowerCase() ===
        linkedSignatory.email.toLowerCase()
    );

  return (
    <section aria-label="Recipients" className="space-y-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="font-semibold">Recipients</h2>
        {editable && (
          <div className="flex flex-wrap gap-2">
            <Button
              type="button"
              variant="outline"
              disabled={full}
              onClick={() => add()}
            >
              Add recipient
            </Button>
            {linkedSignatory && (
              <Button
                type="button"
                variant="outline"
                disabled={full || signatoryAlreadyAdded}
                onClick={() => add(linkedSignatory)}
              >
                {consultantSignatory
                  ? "Use linked consultant"
                  : "Use linked client signatory"}
              </Button>
            )}
          </div>
        )}
      </div>
      {recipients.map((person, index) => {
        const assigned = fields.some(field => field.recipient_id === person.id);

        return (
          <fieldset
            key={person.id}
            disabled={!editable}
            aria-label={`Recipient ${index + 1}`}
            className="space-y-2 rounded-lg border border-border p-3"
          >
            <legend className="px-1 text-sm">Recipient {index + 1}</legend>
            <div>
              <Label htmlFor={`${person.id}-name`}>Name</Label>
              <Input
                id={`${person.id}-name`}
                required
                maxLength={200}
                value={person.name}
                onChange={event =>
                  update(person.id, { name: event.target.value })
                }
              />
            </div>
            <div>
              <Label htmlFor={`${person.id}-email`}>Email</Label>
              <Input
                id={`${person.id}-email`}
                type="email"
                required
                maxLength={254}
                value={person.email}
                onChange={event =>
                  update(person.id, { email: event.target.value })
                }
              />
            </div>
            <div>
              <Label htmlFor={`${person.id}-role`}>Role</Label>
              <select
                id={`${person.id}-role`}
                className="signatures-select"
                value={person.role}
                disabled={assigned}
                onChange={event =>
                  update(person.id, {
                    role: event.target.value as Recipient["role"],
                    authentication:
                      event.target.value === "cc"
                        ? "email_link"
                        : person.authentication || "email_link",
                  })
                }
              >
                <option value="signer">Signer</option>
                <option value="reviewer">Reviewer</option>
                <option value="cc">Copy recipient</option>
              </select>
            </div>
            <div>
              <Label htmlFor={`${person.id}-authentication`}>
                Signing verification
              </Label>
              <select
                id={`${person.id}-authentication`}
                className="signatures-select"
                value={person.authentication || "email_link"}
                disabled={person.role === "cc"}
                aria-describedby={`${person.id}-authentication-help`}
                onChange={event =>
                  update(person.id, {
                    authentication: event.target
                      .value as Recipient["authentication"],
                  })
                }
              >
                {Object.entries(authenticationLabels).map(([value, label]) => (
                  <option key={value} value={value}>
                    {label}
                  </option>
                ))}
              </select>
              <p
                id={`${person.id}-authentication-help`}
                className="mt-1 text-xs text-muted-foreground"
              >
                Links permit viewing. Codes verify mailbox access before
                completion, without a signing account.
              </p>
            </div>
            {assigned && (
              <p className="text-xs text-muted-foreground">
                Reassign or remove this recipient’s fields before changing their
                role or removing them.
              </p>
            )}
            {editable && (
              <Button
                type="button"
                variant="outline"
                disabled={assigned}
                onClick={() =>
                  change(recipients.filter(item => item.id !== person.id))
                }
              >
                Remove recipient
              </Button>
            )}
          </fieldset>
        );
      })}
    </section>
  );
}
