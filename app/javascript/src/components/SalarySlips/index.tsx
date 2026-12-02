import React, { useEffect, useState } from "react";
import useDialogReturnFocus from "../../hooks/useDialogReturnFocus";
import Api from "apis/api";
import { useUserContext } from "context/UserContext";
import { t } from "../../i18n";
import { Button } from "../ui/button";
import { Input } from "../ui/input";
import { Label } from "../ui/label";
import { Badge } from "../ui/badge";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "../ui/select";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "../ui/dialog";

type Slip = {
  id: number;
  employee_name: string;
  employee_email?: string;
  pay_month: string;
  source: string;
  status: "draft" | "published" | "withdrawn";
  filename: string;
};
type Archive = {
  salary_slips: Slip[];
  can_manage: boolean;
  employments: { id: number; name: string; email: string }[];
  pagination: { page: number; pages: number };
};
type Upload = { file: File; employee: string; month: string; error?: string };

const SalarySlipArchive = () => {
  const { company } = useUserContext();
  const linkParams = new URLSearchParams(window.location.search);
  const wrongWorkspace =
    !!linkParams.get("company_id") &&
    linkParams.get("company_id") !== String(company?.id);
  const [archive, setArchive] = useState<Archive | null>(null);
  const [month, setMonth] = useState(linkParams.get("month") || "");
  const [notice, setNotice] = useState("");
  const [page, setPage] = useState(1);
  const [refresh, setRefresh] = useState(0);
  const [uploads, setUploads] = useState<Upload[]>([]);
  const [source, setSource] = useState("");
  const [busy, setBusy] = useState(false);
  const dialogFocus = useDialogReturnFocus();
  const [error, setError] = useState("");
  const [confirmation, setConfirmation] = useState<{
    slip: Slip;
    action: "publish" | "withdraw" | "email" | "delete";
    companyId?: number;
  } | null>(null);

  const fail = (failure: any) =>
    setError(failure?.response?.data?.errors || t("salarySlips.failed"));

  useEffect(() => {
    let active = true;
    setArchive(null);
    if (wrongWorkspace) return;
    Api.get("/salary_slips", { params: { month, page } })
      .then(({ data }) => active && setArchive(data))
      .catch(failure => active && fail(failure));

    return () => {
      active = false;
    };
  }, [month, page, refresh, wrongWorkspace]);

  const saveDrafts = async (event: React.FormEvent) => {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      for (const upload of uploads) {
        const body = new FormData();
        body.append("salary_slip[employment_id]", upload.employee);
        body.append("salary_slip[pay_month]", `${upload.month}-01`);
        body.append("salary_slip[source]", source);
        body.append("salary_slip[file]", upload.file);
        try {
          await Api.post("/salary_slips", body);
          setUploads(previous =>
            previous.filter(item => item.file !== upload.file)
          );
        } catch (failure: any) {
          setUploads(previous =>
            previous.map(item =>
              item.file === upload.file
                ? {
                    ...item,
                    error:
                      failure?.response?.data?.errors ||
                      t("salarySlips.failed"),
                  }
                : item
            )
          );
        }
      }
    } finally {
      setBusy(false);
      setRefresh(value => value + 1);
    }
  };

  const changeStatus = async () => {
    if (!confirmation) return;
    setBusy(true);
    setError("");
    try {
      if (confirmation.action === "delete") {
        await Api.delete(`/salary_slips/${confirmation.slip.id}`);
      } else {
        await Api.post(
          `/salary_slips/${confirmation.slip.id}/${confirmation.action}`,
          confirmation.action === "email"
            ? {
                company_id: confirmation.companyId,
                expected_recipient_email: confirmation.slip.employee_email,
              }
            : undefined
        );
      }

      if (confirmation.action === "email") {
        setNotice(t("salarySlips.emailQueued"));
      } else {
        setRefresh(value => value + 1);
      }
      setConfirmation(null);
    } catch (failure) {
      fail(failure);
    } finally {
      setBusy(false);
    }
  };

  const download = async (slip: Slip) => {
    setBusy(true);
    setError("");
    try {
      const { data } = await Api.get(`/salary_slips/${slip.id}/download`, {
        responseType: "blob",
        skipErrorToast: true,
      });
      const url = URL.createObjectURL(data);
      const link = document.createElement("a");
      link.href = url;
      link.download = `salary-slip-${slip.pay_month.slice(0, 7)}.pdf`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch (failure: any) {
      if (failure?.response?.status === 404) {
        setError(t("documentUnavailable"));
      } else {
        fail(failure);
      }
    } finally {
      setBusy(false);
    }
  };

  const deletingSlip = confirmation?.action === "delete";

  return (
    <main className="mx-auto max-w-7xl space-y-6 p-4 md:p-8">
      <header>
        <h1
          className="text-2xl font-semibold"
          ref={dialogFocus.fallbackRef}
          tabIndex={-1}
        >
          {t("salarySlips.title")}
        </h1>
        <p className="mt-2 text-sm text-muted-foreground">
          {t("salarySlips.description")}
        </p>
      </header>
      {wrongWorkspace && <p role="alert">{t("salarySlips.workspaceNotice")}</p>}
      {notice && <p role="status">{notice}</p>}
      {error && !confirmation && (
        <p
          role="alert"
          className="rounded-md border border-destructive p-3 text-sm text-destructive"
        >
          {error}
        </p>
      )}
      {archive?.can_manage && (
        <form
          className="space-y-4 rounded-lg border bg-card p-5"
          onSubmit={saveDrafts}
        >
          <h2 className="font-semibold">{t("salarySlips.import")}</h2>
          <p className="text-sm text-muted-foreground">
            {t("salarySlips.importHelp")}
          </p>
          <div className="grid gap-4 md:grid-cols-2">
            <div className="space-y-2">
              <Label htmlFor="slip-source">{t("salarySlips.source")}</Label>
              <Input
                required
                disabled={busy}
                id="slip-source"
                maxLength={100}
                value={source}
                onChange={event => setSource(event.target.value)}
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="slip-files">{t("salarySlips.files")}</Label>
              <Input
                accept="application/pdf"
                disabled={busy}
                id="slip-files"
                multiple
                type="file"
                onChange={event => {
                  const files = Array.from(event.target.files || []);
                  event.target.value = "";
                  if (
                    files.length > 20 ||
                    files.some(file => file.size > 5 * 1024 * 1024)
                  ) {
                    setError(t("salarySlips.fileLimit"));

                    return;
                  }
                  setError("");
                  setUploads(
                    files.map(file => ({ file, employee: "", month: "" }))
                  );
                }}
              />
            </div>
          </div>
          {uploads.map((upload, index) => (
            <div
              className="grid items-center gap-3 rounded-md border p-3 md:grid-cols-3"
              key={`${upload.file.name}-${index}`}
            >
              <div className="space-y-2">
                <span className="break-all text-sm">{upload.file.name}</span>
                <Button
                  aria-label={`${t("remove")} ${upload.file.name}`}
                  disabled={busy}
                  size="sm"
                  type="button"
                  variant="outline"
                  onClick={() =>
                    setUploads(items =>
                      items.filter(item => item.file !== upload.file)
                    )
                  }
                >
                  {t("remove")}
                </Button>
              </div>
              <Select
                disabled={busy}
                value={upload.employee}
                onValueChange={employee =>
                  setUploads(items =>
                    items.map((item, position) =>
                      position === index ? { ...item, employee } : item
                    )
                  )
                }
              >
                <SelectTrigger
                  aria-label={`${t("salarySlips.employee")} ${
                    upload.file.name
                  }`}
                >
                  <SelectValue placeholder={t("salarySlips.chooseEmployee")} />
                </SelectTrigger>
                <SelectContent>
                  {archive.employments.map(employee => (
                    <SelectItem key={employee.id} value={String(employee.id)}>
                      {employee.name} ({employee.email})
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              <Input
                aria-label={`${t("salarySlips.payMonth")} ${upload.file.name}`}
                disabled={busy}
                required
                type="month"
                value={upload.month}
                onChange={event =>
                  setUploads(items =>
                    items.map((item, position) =>
                      position === index
                        ? { ...item, month: event.target.value }
                        : item
                    )
                  )
                }
              />
              {upload.error && (
                <p
                  className="text-sm text-destructive md:col-span-3"
                  role="alert"
                >
                  {upload.file.name}: {upload.error}
                </p>
              )}
            </div>
          ))}
          <Button
            disabled={
              busy ||
              !uploads.length ||
              uploads.some(upload => !upload.employee || !upload.month)
            }
            type="submit"
          >
            {t("salarySlips.saveDrafts")}
          </Button>
        </form>
      )}
      <div className="flex max-w-sm items-end gap-3">
        <div className="flex-1 space-y-2">
          <Label htmlFor="slip-filter">{t("salarySlips.payMonth")}</Label>
          <Input
            disabled={busy}
            id="slip-filter"
            type="month"
            value={month}
            onChange={event => {
              setMonth(event.target.value);
              setPage(1);
            }}
          />
        </div>
        <Button
          disabled={busy || !month}
          variant="outline"
          onClick={() => {
            setMonth("");
            setPage(1);
          }}
        >
          {t("salarySlips.allMonths")}
        </Button>
      </div>
      {wrongWorkspace ? null : !archive ? (
        <p role="status">
          {error ? t("salarySlips.unavailable") : t("loading")}
        </p>
      ) : archive.salary_slips.length === 0 ? (
        <p className="rounded-lg border p-8 text-sm text-muted-foreground">
          {t("salarySlips.empty")}
        </p>
      ) : (
        <div className="overflow-x-auto rounded-lg border">
          <table className="w-full text-left text-sm">
            <thead className="border-b bg-muted/40">
              <tr>
                {[
                  "employee",
                  "payMonth",
                  "source",
                  "files",
                  "status",
                  "actions",
                ].map(key => (
                  <th className="p-3 font-medium" key={key}>
                    {t(`salarySlips.${key}`)}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {archive.salary_slips.map(slip => (
                <tr className="border-b last:border-0" key={slip.id}>
                  <td className="p-3">{slip.employee_name}</td>
                  <td className="whitespace-nowrap p-3 tabular-nums">
                    {slip.pay_month.slice(0, 7)}
                  </td>
                  <td className="p-3">{slip.source}</td>
                  <td className="max-w-xs break-all p-3">{slip.filename}</td>
                  <td className="p-3">
                    <Badge variant="secondary">
                      {t(`salarySlips.${slip.status}`)}
                    </Badge>
                  </td>
                  <td className="p-3">
                    <div className="flex gap-2">
                      <Button
                        disabled={busy}
                        size="sm"
                        variant="outline"
                        onClick={() => download(slip)}
                      >
                        {t("download")}
                      </Button>
                      {archive.can_manage && slip.status === "draft" && (
                        <Button
                          disabled={busy}
                          size="sm"
                          onClick={event => {
                            dialogFocus.remember(event);
                            setError("");
                            setConfirmation({ slip, action: "publish" });
                          }}
                        >
                          {t("salarySlips.publish")}
                        </Button>
                      )}
                      {archive.can_manage && slip.status !== "withdrawn" && (
                        <Button
                          disabled={busy}
                          size="sm"
                          variant="ghost"
                          onClick={event => {
                            dialogFocus.remember(event);
                            setError("");
                            setConfirmation({ slip, action: "withdraw" });
                          }}
                        >
                          {t("salarySlips.withdraw")}
                        </Button>
                      )}
                      {archive.can_manage &&
                        slip.status === "published" &&
                        slip.employee_email && (
                          <Button
                            disabled={busy}
                            size="sm"
                            variant="outline"
                            onClick={event => {
                              dialogFocus.remember(event);
                              setError("");
                              setConfirmation({
                                slip,
                                action: "email",
                                companyId: company?.id,
                              });
                            }}
                          >
                            {t("salarySlips.email")}
                          </Button>
                        )}
                      {archive.can_manage && (
                        <Button
                          disabled={busy}
                          size="sm"
                          variant="destructive"
                          onClick={event => {
                            dialogFocus.remember(event);
                            setError("");
                            setConfirmation({ slip, action: "delete" });
                          }}
                        >
                          {t("delete")}
                        </Button>
                      )}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {archive && (
        <nav
          aria-label={t("pagination")}
          className="flex items-center justify-end gap-3 text-sm"
        >
          <Button
            disabled={busy || archive.pagination.page <= 1}
            variant="outline"
            onClick={() => setPage(archive.pagination.page - 1)}
          >
            {t("previous")}
          </Button>
          <span>{t("salarySlips.page", archive.pagination)}</span>
          <Button
            disabled={
              busy || archive.pagination.page >= archive.pagination.pages
            }
            variant="outline"
            onClick={() => setPage(archive.pagination.page + 1)}
          >
            {t("next")}
          </Button>
        </nav>
      )}
      <Dialog
        open={!!confirmation}
        onOpenChange={open => !busy && !open && setConfirmation(null)}
      >
        <DialogContent onCloseAutoFocus={dialogFocus.restore}>
          <DialogHeader>
            <DialogTitle>
              {t(`salarySlips.${confirmation?.action || "publish"}`)}
            </DialogTitle>
          </DialogHeader>
          {error && (
            <p className="text-sm text-destructive" role="alert">
              {error}
            </p>
          )}
          <p className="text-sm">
            {confirmation?.slip.employee_name} ·{" "}
            {confirmation?.slip.pay_month.slice(0, 7)}
          </p>
          {confirmation?.action === "delete" && (
            <div className="min-w-0 space-y-1 break-words text-sm">
              <p className="font-medium">{confirmation.slip.filename}</p>
              <p className="text-muted-foreground">
                {confirmation.slip.source} ·{" "}
                {t(`salarySlips.${confirmation.slip.status}`)}
              </p>
            </div>
          )}
          {confirmation?.action === "email" && (
            <p className="break-all text-sm">
              {confirmation.slip.employee_email}
            </p>
          )}
          <DialogDescription>
            {t(
              confirmation?.action === "email"
                ? "salarySlips.emailHelp"
                : confirmation?.action === "withdraw"
                ? "salarySlips.withdrawHelp"
                : confirmation?.action === "delete"
                ? "salarySlips.deleteHelp"
                : "salarySlips.publishHelp"
            )}
          </DialogDescription>
          <div className="flex justify-end gap-2">
            <Button
              disabled={busy}
              variant="outline"
              onClick={() => setConfirmation(null)}
            >
              {t("cancel")}
            </Button>
            <Button
              disabled={busy}
              variant={deletingSlip ? "destructive" : "default"}
              className={
                deletingSlip ? "bg-red-600 hover:bg-red-700" : undefined
              }
              onClick={changeStatus}
            >
              {t(deletingSlip ? "salarySlips.delete" : "confirm")}
            </Button>
          </div>
        </DialogContent>
      </Dialog>
    </main>
  );
};

const SalarySlips = () => {
  const { company } = useUserContext();

  return <SalarySlipArchive key={company?.id} />;
};

export default SalarySlips;
