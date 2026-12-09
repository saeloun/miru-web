import React, { useCallback, useEffect, useRef, useState } from "react";
import { Link, useBeforeUnload, useBlocker } from "react-router-dom";
import Api, { BEFORE_WORKSPACE_CHANGE } from "apis/api";
import { Button } from "../ui/button";
import { Input } from "../ui/input";
import { Label } from "../ui/label";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "../ui/dialog";
import {
  download,
  endpoint,
  failureMessage,
  originalBytes,
  originalPath,
  quiet,
  uploadDocuments,
} from "./api";
import type { Field, SigningRequest } from "./types";
import Fields from "./Fields";
import Recipients from "./Recipients";
import PdfPages from "./PdfPages";
import ReviewPanel from "./ReviewPanel";
import DeliveryPanel from "./DeliveryPanel";

export default function Editor({
  id,
  companyId,
}: {
  id: string;
  companyId: string | number;
}) {
  const [record, setRecord] = useState<SigningRequest | null>(null);
  const [draft, setDraft] = useState({
    title: "",
    recipients: [] as SigningRequest["revision"]["recipients"],
    fields: [] as Field[],
  });
  const [saved, setSaved] = useState("");
  const [selected, setSelected] = useState("");
  const [preview, setPreview] = useState({ document: "", page: 1 });
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [conflict, setConflict] = useState(false);
  const [files, setFiles] = useState<File[]>([]);
  const [notice, setNotice] = useState("");
  const [reviewDirty, setReviewDirty] = useState(false);
  const [reviewKey, setReviewKey] = useState(0);
  const [confirm, setConfirm] = useState<
    "reload" | "replace" | "remove-supplements" | "version" | "save" | null
  >(null);
  const [version, setVersion] = useState("");
  const mounted = useRef(true);
  const dirty = Boolean(record) && JSON.stringify(draft) !== saved;
  const blocker = useBlocker(dirty || reviewDirty || busy);
  useEffect(() => {
    const guard = event => {
      if (dirty || reviewDirty || busy) {
        event.preventDefault();
        setError(
          "Save your edits or leave the editor before changing workspaces."
        );
      }
    };
    window.addEventListener(BEFORE_WORKSPACE_CHANGE, guard);

    return () => window.removeEventListener(BEFORE_WORKSPACE_CHANGE, guard);
  }, [dirty, reviewDirty, busy]);

  useBeforeUnload(
    useCallback(
      event => {
        if (dirty || reviewDirty || busy) {
          event.preventDefault();
          event.returnValue = "";
        }
      },
      [dirty, reviewDirty, busy]
    )
  );

  const reset = (value: SigningRequest) => {
    const next = {
      title: value.revision.title,
      recipients: value.revision.recipients,
      fields: value.revision.fields,
    };
    setRecord(value);
    setDraft(next);
    setSaved(JSON.stringify(next));
    setConflict(false);
    setError("");
    if (value.agreement_backed) setFiles([]);
    setSelected(value.revision.fields[0]?.id || "");
    setPreview({ document: value.revision.documents[0].key, page: 1 });
  };

  const updateDelivery = useCallback((value: SigningRequest) => {
    setRecord(current =>
      current &&
      current.id === value.id &&
      current.revision.id === value.revision.id &&
      value.lock_version >= current.lock_version
        ? value
        : current
    );
  }, []);

  useEffect(() => {
    mounted.current = true;
    const controller = new window.AbortController();
    Api.get(endpoint(id), { ...quiet, signal: controller.signal })
      .then(({ data }) => {
        if (mounted.current) reset(data.signature_request);
      })
      .catch(failure => {
        if (mounted.current) setError(failureMessage(failure));
      });

    return () => {
      mounted.current = false;
      controller.abort();
    };
  }, [id]);

  const load = async (revision?: string) => {
    setBusy(true);
    try {
      const path =
        revision && revision !== String(record?.current_revision_id)
          ? `${endpoint(id)}/revisions/${revision}`
          : endpoint(id);
      const { data } = await Api.get(path, quiet);
      if (mounted.current) {
        reset(data.signature_request);
        setReviewKey(value => value + 1);
      }
    } catch (failure) {
      if (mounted.current) setError(failureMessage(failure));
    } finally {
      if (mounted.current) setBusy(false);
    }
  };

  const save = async (discardReview = false) => {
    if (!record || busy || conflict) return;

    if (reviewDirty && !discardReview) {
      setConfirm("save");

      return;
    }
    setBusy(true);
    setError("");
    try {
      const { data } = await Api.patch(
        endpoint(id),
        {
          signature_request: {
            company_id: companyId,
            lock_version: record.lock_version,
            ...draft,
          },
        },
        quiet
      );
      if (mounted.current) reset(data.signature_request);
    } catch (failure: any) {
      if (mounted.current) {
        setError(failureMessage(failure));
        setConflict(failure?.response?.status === 409);
      }
    } finally {
      if (mounted.current) setBusy(false);
    }
  };

  const replace = async (remove = false) => {
    if (!record || busy || dirty || conflict) return;

    if (
      remove &&
      (!record.agreement_backed || record.revision.documents.length < 2)
    ) {
      return;
    }

    if (!remove && !files.length) return;

    setConfirm(null);
    setBusy(true);
    setError("");
    try {
      const value = await uploadDocuments(
        remove ? [] : files,
        {
          company_id: companyId,
          lock_version: record.lock_version,
          ...(record.agreement_backed && {
            source_mode: remove ? "remove_supplements" : "supplements",
          }),
        },
        record.id
      );
      if (mounted.current) {
        reset(value);
        setFiles([]);
        setNotice(
          record.agreement_backed
            ? "Supporting documents updated. Review and approve this new version before sending."
            : "Place fields again on the new source. Earlier versions remain in history."
        );
      }
    } catch (failure: any) {
      if (mounted.current) {
        setError(failureMessage(failure));
        if (record.agreement_backed) {
          setConflict(failure?.response?.status === 409);
        }
      }
    } finally {
      if (mounted.current) setBusy(false);
    }
  };

  const select = (field: Field) => {
    setSelected(field.id);
    setPreview({ document: field.document_id, page: field.page });
  };

  const change = (field: Field, patch: Partial<Field>) => {
    const updates = { ...patch };
    for (const key of ["x", "y", "width", "height"] as const) {
      const value = updates[key];
      if (value !== undefined) updates[key] = Math.round(value * 100) / 100;
    }
    const next = { ...field, ...updates };
    setDraft(value => ({
      ...value,
      fields: value.fields.map(item =>
        item.id === field.id ? { ...item, ...updates } : item
      ),
    }));
    if ("page" in patch || "document_id" in patch) {
      setPreview({ document: next.document_id, page: next.page });
    }
  };

  const revisionId = record?.revision.id;
  const loadSource = useCallback(
    (
      key: string,
      signal: InstanceType<typeof window.AbortController>["signal"]
    ) => originalBytes(originalPath(Number(id), revisionId!, key), signal),
    [id, revisionId]
  );

  if (!record) {
    return (
      <div className="p-6">
        {error ? (
          <div role="alert">
            <p>{error}</p>
            <Button onClick={() => void load()}>Retry</Button>
          </div>
        ) : (
          <p role="status">Loading signing draft…</p>
        )}
      </div>
    );
  }
  const historical = record.revision.id !== record.current_revision_id;
  const editable =
    !historical &&
    [
      "draft",
      "under_review",
      "changes_requested",
      "approved",
      "cancelled",
    ].includes(record.revision.status);
  const documents = record.revision.documents;
  const agreementBacked = record.agreement_backed;
  const sourceSection = agreementBacked
    ? "Supporting documents"
    : "Replace sources";

  const confirmSourceChange =
    confirm === "replace" || confirm === "remove-supplements";

  const confirmSourceLabel =
    confirm === "remove-supplements"
      ? "Remove supporting documents"
      : "Update supporting documents";

  return (
    <div className="signature-workspace space-y-5 p-4 lg:p-6">
      <Link to="/agreements" className="text-primary underline">
        All documents
      </Link>
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <h1 className="text-xl font-semibold">
            {historical ? "Historical version" : "Prepare document for signing"}
          </h1>
          <p className="text-sm text-muted-foreground">
            Version {record.revision.number} ·{" "}
            {record.revision.status.replace(/_/g, " ")}
          </p>
        </div>
        <div>
          <Label htmlFor="document-version">Document version</Label>
          <select
            id="document-version"
            className="signatures-select"
            value={record.revision.id}
            disabled={busy}
            onChange={event => {
              if (dirty || reviewDirty) {
                setVersion(event.target.value);
                setConfirm("version");
              } else void load(event.target.value);
            }}
          >
            {record.revisions.map(revision => (
              <option key={revision.id} value={revision.id}>
                Version {revision.number}
              </option>
            ))}
          </select>
        </div>
      </div>
      {historical && (
        <p className="rounded-md border border-border p-3 text-sm">
          This historical version is read-only. Select the latest version to
          continue editing.
        </p>
      )}
      {notice && <p role="status">{notice}</p>}
      {error && (
        <div role="alert" className="space-y-2">
          <p className="text-destructive">{error}</p>
          {conflict && (
            <Button
              type="button"
              variant="outline"
              onClick={() => setConfirm("reload")}
            >
              Reload latest
            </Button>
          )}
        </div>
      )}
      <form
        onSubmit={event => {
          event.preventDefault();
          void save();
        }}
        className="space-y-4"
      >
        <div className="flex flex-wrap items-end gap-3">
          <div className="min-w-0 flex-1">
            <Label htmlFor="signing-title">Document title</Label>
            <Input
              id="signing-title"
              value={draft.title}
              required
              maxLength={200}
              disabled={busy || !editable}
              onChange={event =>
                setDraft(value => ({ ...value, title: event.target.value }))
              }
            />
          </div>
          {editable && (
            <Button
              type="submit"
              disabled={
                busy ||
                (!dirty && Boolean(record.revision.signing_options)) ||
                conflict
              }
            >
              {busy
                ? "Saving…"
                : !record.revision.signing_options
                ? "Save new version"
                : "Save changes"}
            </Button>
          )}
        </div>
        <p role="status" className="text-sm text-muted-foreground">
          {busy ? "Saving…" : dirty ? "Unsaved changes" : "All changes saved"}
        </p>
        <div className="signature-layout">
          <PdfPages
            loadSource={loadSource}
            documents={documents}
            fields={draft.fields}
            selected={selected}
            preview={preview}
            setPreview={setPreview}
            select={select}
            change={change}
            editable={editable && !busy}
          />
          <fieldset disabled={busy} className="min-w-0 space-y-5">
            <Recipients
              recipients={draft.recipients}
              fields={draft.fields}
              editable={editable}
              clientSignatory={record.client_signatory}
              consultantSignatory={record.consultant_signatory}
              change={recipients =>
                setDraft(value => ({ ...value, recipients }))
              }
            />
            <Fields
              documents={documents}
              fields={draft.fields}
              recipients={draft.recipients}
              selected={selected}
              select={select}
              change={change}
              editable={editable}
              remove={field => {
                setDraft(value => ({
                  ...value,
                  fields: value.fields.filter(item => item.id !== field.id),
                }));
                setSelected("");
              }}
              add={() => {
                const field: Field = {
                  id: window.crypto.randomUUID(),
                  document_id: preview.document || documents[0].key,
                  recipient_id: draft.recipients.find(
                    person => person.role === "signer"
                  )!.id,
                  page: preview.page,
                  type: "signature",
                  label: `Signature ${draft.fields.length + 1}`,
                  required: true,
                  read_only: false,
                  x: 10,
                  y: 70,
                  width: 30,
                  height: 8,
                };

                setDraft(value => ({
                  ...value,
                  fields: [...value.fields, field],
                }));
                select(field);
              }}
            />
          </fieldset>
        </div>
      </form>
      <ReviewPanel
        key={`${record.revision.id}:${reviewKey}`}
        record={record}
        companyId={companyId}
        disabled={dirty || conflict}
        busy={busy}
        onRecordChange={setRecord}
        onBusyChange={setBusy}
        onDirtyChange={setReviewDirty}
        reload={() => setConfirm("reload")}
      />
      <DeliveryPanel
        key={`${companyId}:${record.revision.id}`}
        record={record}
        companyId={companyId}
        disabled={dirty || reviewDirty || conflict}
        busy={busy}
        onRecordChange={updateDelivery}
        onBusyChange={setBusy}
        reload={() => setConfirm("reload")}
      />
      <section aria-label="Original documents" className="space-y-2">
        <h2 className="font-semibold">Original documents</h2>
        {documents.map(document => (
          <Button
            key={document.key}
            type="button"
            variant="outline"
            className="mr-2 max-w-full break-all"
            onClick={async () => {
              try {
                download(
                  new Blob(
                    [
                      await originalBytes(
                        originalPath(
                          record.id,
                          record.revision.id,
                          document.key
                        )
                      ),
                    ],
                    { type: "application/pdf" }
                  ),
                  document.filename
                );
              } catch (failure) {
                if (mounted.current) setError(failureMessage(failure));
              }
            }}
          >
            Download original: {document.filename}
          </Button>
        ))}
      </section>
      {editable && (
        <section
          aria-label={sourceSection}
          className="space-y-2 rounded-lg border border-border p-4"
        >
          <h2 className="font-semibold">
            {agreementBacked ? sourceSection : "Upload a revised source"}
          </h2>
          <p className="text-sm text-muted-foreground">
            {agreementBacked
              ? "Select the complete set of supporting PDFs for this agreement. Saving them replaces any current supporting PDFs."
              : "Export updated documents as flat, unlocked PDFs. Replacing sources clears field placement and approval. Earlier versions are retained."}
          </p>
          <Label htmlFor="replacement-pdfs">
            {agreementBacked ? "Supporting PDFs" : "Replacement PDFs"}
          </Label>
          <Input
            key={
              agreementBacked ? `${record.revision.id}:${reviewKey}` : undefined
            }
            id="replacement-pdfs"
            type="file"
            multiple
            accept=".pdf,application/pdf"
            disabled={busy}
            onChange={event => setFiles(Array.from(event.target.files || []))}
          />
          <Button
            type="button"
            variant="outline"
            disabled={busy || dirty || conflict || !files.length}
            onClick={() => setConfirm("replace")}
          >
            {agreementBacked ? "Save supporting PDFs" : "Replace sources"}
          </Button>
          {agreementBacked && documents.length > 1 && (
            <Button
              type="button"
              variant="outline"
              disabled={busy || dirty || conflict}
              onClick={() => setConfirm("remove-supplements")}
            >
              Remove supporting PDFs
            </Button>
          )}
          {dirty && (
            <p className="text-sm text-muted-foreground">
              {agreementBacked
                ? "Save your edits before changing supporting PDFs."
                : "Save your edits before replacing the source."}
            </p>
          )}
        </section>
      )}
      <Dialog
        open={Boolean(confirm) || blocker.state === "blocked"}
        onOpenChange={open => {
          if (!open && !busy) {
            setConfirm(null);
            if (blocker.state === "blocked") blocker.reset();
          }
        }}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>
              {confirmSourceChange
                ? agreementBacked
                  ? `${confirmSourceLabel}?`
                  : "Replace source documents?"
                : confirm === "save"
                ? "Save a new version?"
                : "Unsaved changes"}
            </DialogTitle>
            <DialogDescription>
              {confirmSourceChange
                ? agreementBacked
                  ? "This creates a new version that requires fresh approval. The original agreement and its fields stay in place. Fields on replaced or removed PDFs and any unsent review text are cleared. Your previous version remains available."
                  : "This creates a new version and clears field placements, approval and any unsent review text. Your previous version remains available."
                : confirm === "save"
                ? "Saving creates a new version and discards your unsent review comment or approval evidence. Keep editing to preserve that text."
                : "Reloading or leaving discards your unsaved edits. Keep editing to preserve them."}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-wrap justify-end gap-2">
            <Button
              type="button"
              variant="outline"
              disabled={busy}
              onClick={() => {
                setConfirm(null);
                if (blocker.state === "blocked") blocker.reset();
              }}
            >
              Keep editing
            </Button>
            <Button
              type="button"
              disabled={busy}
              onClick={() => {
                if (confirmSourceChange) {
                  void replace(confirm === "remove-supplements");

                  return;
                }

                if (confirm === "save") {
                  setConfirm(null);
                  void save(true);

                  return;
                }

                if (confirm) {
                  const target = confirm === "version" ? version : undefined;
                  setConfirm(null);
                  void load(target);
                } else if (blocker.state === "blocked") blocker.proceed();
              }}
            >
              {confirmSourceChange
                ? agreementBacked
                  ? confirmSourceLabel
                  : "Replace and clear fields"
                : confirm === "save"
                ? "Discard review text and save"
                : confirm
                ? "Discard and reload"
                : "Discard and leave"}
            </Button>
          </div>
        </DialogContent>
      </Dialog>
    </div>
  );
}
