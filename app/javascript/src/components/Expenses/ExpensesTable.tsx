import React, { useCallback, useEffect, useRef, useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { ColumnDef } from "@tanstack/react-table";
import Loader from "common/Loader/index";
import useInfiniteLoadTrigger from "../../hooks/useInfiniteLoadTrigger";
import { currencyList } from "constants/currencyList";
import { Card, CardContent, CardHeader, CardTitle } from "../ui/card";
import { Button } from "../ui/button";
import { Badge } from "../ui/badge";
import { DataTable } from "../ui/data-table";
import { HighlightedCell } from "../ui/highlight-text";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuTrigger,
} from "../ui/dropdown-menu";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "../ui/dialog";
import { Input } from "../ui/input";
import { Label } from "../ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "../ui/select";
import { Textarea } from "../ui/textarea";
import {
  Plus,
  DotsThree,
  PencilSimple,
  Trash,
  Receipt,
  CurrencyDollar,
  Calendar,
  CheckCircle,
  XCircle,
  ArrowUp,
  ArrowDown,
  FileText,
} from "phosphor-react";
import { useUserContext } from "../../context/UserContext";
import { expensesApi } from "apis/api";
import { currencyFormat } from "../../helpers/currency";
import { buildDateParseFormats } from "../../helpers/dateParseFormats";
import { toast } from "sonner";
import { i18n } from "../../i18n";
import ReceiptPreviewDialog from "./ReceiptPreviewDialog";
import { RECEIPT_ACCEPT, receiptUploadError } from "./receiptUploads";
import { findCategoryMeta } from "./utils";
import { useLocation, useNavigate } from "react-router-dom";
import dayjs from "dayjs";
import customParseFormat from "dayjs/plugin/customParseFormat";
import CustomDatePicker from "common/CustomDatePicker";

dayjs.extend(customParseFormat);

const EXPENSE_CURRENCY_OPTIONS = Array.from(
  new Set(currencyList.map(currency => currency.code))
).sort();

interface Expense {
  id: string;
  date: string;
  description: string;
  amount: string;
  currency: string;
  category: string;
  vendor?: string;
  client?: string;
  project?: string;
  receipts?: string[];
  notes?: string;
  expenseType: "business" | "personal";
  status: "submitted" | "approved" | "rejected" | "paid";
  paidAt?: string | null;
  approvedAt?: string | null;
  createdBy?: string;
  createdAt?: string;
}

interface ExpenseOption {
  name: string;
  label?: string;
  icon?: React.ReactNode;
  color?: string;
  iconColor?: string;
}

interface ExpensesData {
  expenses: Expense[];
  categories: ExpenseOption[];
  summary: {
    baseCurrency: string;
    totalAmount: string;
    businessAmount: string;
    personalAmount: string;
    thisMonthCount: number;
    excludedCurrencyCount: number;
  };
  paginationDetails: {
    page: number;
    pages: number;
    total: number;
    next: number | null;
  };
}

const isCustomExpenseCategory = (
  category: string,
  categories: ExpenseOption[]
) => {
  const trimmedCategory = category.trim();

  return (
    trimmedCategory.length > 0 &&
    !categories.some(option => option.name === trimmedCategory)
  );
};

const fetchExpenses = async (
  filter: string = "all",
  page: number = 1,
  perPage: number = 25
): Promise<ExpensesData> => {
  const response = await expensesApi.index(
    [
      filter !== "all" ? `status=${filter}` : "",
      `page=${page}`,
      `per=${perPage}`,
    ]
      .filter(Boolean)
      .join("&")
  );

  const expenses = (response.data.expenses || []).map(expense => ({
    id: String(expense.id),
    date: expense.date,
    description: expense.description,
    notes: expense.notes || "",
    amount: expense.amount ?? "0",
    currency: expense.currency || "USD",
    category: expense.categoryName || "",
    vendor: expense.vendorName || "",
    receipts: expense.receipts || [],
    expenseType: expense.expenseType === "personal" ? "personal" : "business",
    status:
      expense.status === "paid"
        ? "paid"
        : expense.status === "approved"
        ? "approved"
        : expense.status === "rejected"
        ? "rejected"
        : "submitted",
    paidAt: expense.paidAt || null,
    approvedAt: expense.approvedAt || null,
    createdBy: expense.submitterName || "",
  }));

  return {
    expenses,
    categories: response.data.categories || [],
    summary: {
      baseCurrency: response.data.summary?.baseCurrency || "USD",
      totalAmount: response.data.summary?.totalAmount ?? "0",
      businessAmount: response.data.summary?.businessAmount ?? "0",
      personalAmount: response.data.summary?.personalAmount ?? "0",
      thisMonthCount: Number(response.data.summary?.thisMonthCount) || 0,
      excludedCurrencyCount:
        Number(response.data.summary?.excludedCurrencyCount) || 0,
    },
    paginationDetails: {
      page:
        Number(
          response.data.pagy?.page || response.data.paginationDetails?.page
        ) || page,
      pages:
        Number(
          response.data.pagy?.pages || response.data.paginationDetails?.pages
        ) || 1,
      total:
        Number(
          response.data.pagy?.total || response.data.paginationDetails?.total
        ) || expenses.length,
      next:
        response.data.pagy?.next ??
        response.data.paginationDetails?.next ??
        null,
    },
  };
};

const ExpensesTable: React.FC = () => {
  const EXPENSES_BATCH_SIZE = 25;
  const queryClient = useQueryClient();
  const { company, companyRole } = useUserContext();
  const baseCurrency = company?.baseCurrency || company?.base_currency || "USD";
  const dateFormat =
    company?.dateFormat || company?.date_format || "MM-DD-YYYY";
  const location = useLocation();
  const navigate = useNavigate();
  const isNewExpenseRoute = location.pathname.endsWith("/expenses/new");
  const [showAddDialog, setShowAddDialog] = useState(false);
  const [showEditDialog, setShowEditDialog] = useState(false);
  const [showDeleteDialog, setShowDeleteDialog] = useState(false);
  const [showReceiptsDialog, setShowReceiptsDialog] = useState(false);
  const [selectedExpense, setSelectedExpense] = useState<Expense | null>(null);
  const [receiptFiles, setReceiptFiles] = useState<File[]>([]);
  const [visibleExpenses, setVisibleExpenses] = useState<Expense[]>([]);
  const [visibleExpenseCount, setVisibleExpenseCount] = useState(0);
  const [currentPage, setCurrentPage] = useState(1);
  const [totalExpenseCount, setTotalExpenseCount] = useState(0);
  const [hasMoreExpenses, setHasMoreExpenses] = useState(false);
  const [isLoadingMore, setIsLoadingMore] = useState(false);
  const [filteredExpenseCount, setFilteredExpenseCount] = useState<
    number | null
  >(null);

  // Form state
  const [formData, setFormData] = useState({
    date: new Date().toISOString().split("T")[0],
    description: "",
    amount: "",
    currency: baseCurrency,
    category: "",
    vendor: "",
    expenseType: "business",
    notes: "",
  });
  const [customCategorySelected, setCustomCategorySelected] = useState(false);
  const [showAddDatePicker, setShowAddDatePicker] = useState(false);
  const [showEditDatePicker, setShowEditDatePicker] = useState(false);
  const addDatePickerRef = useRef<HTMLDivElement>(null);
  const editDatePickerRef = useRef<HTMLDivElement>(null);

  const toPickerDate = (value?: string) => {
    if (!value) return new Date();
    const parsed = dayjs(value, "YYYY-MM-DD", true);

    return parsed.isValid() ? parsed.toDate() : new Date();
  };

  const normalizeExpenseAmount = (value: string) => {
    const normalizedValue = value.replace(/[^0-9,.-]/g, "").replace(/,/g, "");

    if (
      !normalizedValue ||
      normalizedValue === "-" ||
      normalizedValue === "."
    ) {
      return value.trim();
    }

    return normalizedValue;
  };

  const hasAmount = formData.amount.trim().length > 0;

  const { data, isLoading, error } = useQuery({
    queryKey: ["expenses"],
    queryFn: () => fetchExpenses("all", 1, EXPENSES_BATCH_SIZE),
  });

  const deleteMutation = useMutation({
    mutationFn: async (expenseId: string) => {
      await expensesApi.destroy(expenseId);
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["expenses"] });
      setShowDeleteDialog(false);
    },
    onError: () => {
      toast.error(i18n.t("expenses.failedToDeleteExpense"));
    },
  });

  const createMutation = useMutation({
    mutationFn: async (data: any) => {
      await expensesApi.create(data);
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["expenses"] });
      if (isNewExpenseRoute) {
        navigate("/expenses", { replace: true });
      }
      setShowAddDialog(false);
      resetForm();
    },
    onError: () => {
      toast.error(i18n.t("expenses.failedToCreateExpense"));
    },
  });

  const updateMutation = useMutation({
    mutationFn: async ({ id, data }: { id: string; data: any }) => {
      await expensesApi.update(id, data, {
        headers: {
          "Content-Type": "multipart/form-data",
        },
      });
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["expenses"] });
      setShowEditDialog(false);
      resetForm();
    },
    onError: () => {
      toast.error(i18n.t("expenses.failedToUpdateExpense"));
    },
  });

  const isSaving = createMutation.isPending || updateMutation.isPending;

  const markPaidMutation = useMutation({
    mutationFn: async (expenseId: string) => {
      await expensesApi.markPaid(expenseId);
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["expenses"] });
    },
    onError: () => {
      toast.error(i18n.t("expenses.failedToMarkAsPaid"));
    },
  });

  const approveMutation = useMutation({
    mutationFn: async (expenseId: string) => {
      await expensesApi.approve(expenseId);
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["expenses"] });
    },
    onError: () => {
      toast.error(i18n.t("expenses.failedToApprove"));
    },
  });

  const rejectMutation = useMutation({
    mutationFn: async (expenseId: string) => {
      await expensesApi.reject(expenseId);
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["expenses"] });
    },
    onError: () => {
      toast.error(i18n.t("expenses.failedToReject"));
    },
  });

  const resetForm = useCallback(() => {
    setCustomCategorySelected(false);
    setFormData({
      date: new Date().toISOString().split("T")[0],
      description: "",
      amount: "",
      currency: baseCurrency,
      category: "",
      vendor: "",
      expenseType: "business",
      notes: "",
    });
    setSelectedExpense(null);
    setReceiptFiles([]);
    setShowAddDatePicker(false);
    setShowEditDatePicker(false);
  }, [baseCurrency]);

  const handleAdd = useCallback(() => {
    resetForm();
    setShowAddDialog(true);
  }, [resetForm]);

  const handleEdit = (expense: Expense) => {
    setSelectedExpense(expense);
    const parsedDate = dayjs(
      expense.date,
      buildDateParseFormats(dateFormat),
      true
    );

    setFormData({
      date: parsedDate.isValid()
        ? parsedDate.format("YYYY-MM-DD")
        : expense.date,
      description: expense.description,
      amount: expense.amount,
      currency: expense.currency || baseCurrency,
      category: expense.category,
      vendor: expense.vendor || "",
      expenseType: expense.expenseType === "personal" ? "personal" : "business",
      notes: expense.notes || "",
    });

    setCustomCategorySelected(
      isCustomExpenseCategory(expense.category, categories)
    );
    setReceiptFiles([]);
    setShowEditDialog(true);
  };

  const handleDelete = (expense: Expense) => {
    setSelectedExpense(expense);
    setShowDeleteDialog(true);
  };

  const handleReceiptFiles = (event: React.ChangeEvent<HTMLInputElement>) => {
    const files = Array.from(event.target.files || []);
    const error = receiptUploadError(
      files,
      receiptFiles.length +
        (showEditDialog ? selectedExpense?.receipts?.length || 0 : 0)
    );
    event.target.value = "";
    if (error) {
      toast.error(error);

      return;
    }
    setReceiptFiles(prev => [...prev, ...files]);
  };

  const removeReceiptFile = (index: number) => {
    setReceiptFiles(prev => prev.filter((_, fileIndex) => fileIndex !== index));
  };

  const openReceiptsPreview = (expense: Expense) => {
    setSelectedExpense(expense);
    setShowReceiptsDialog(true);
  };

  const buildExpensePayload = async () => {
    const trimmedCategory = formData.category.trim();

    if (!trimmedCategory) {
      throw new Error("invalid-category");
    }

    const payload = new FormData();

    payload.append("expense[date]", formData.date);
    payload.append("expense[description]", formData.description);
    if (!showEditDialog || formData.notes !== (selectedExpense?.notes || "")) {
      payload.append("expense[notes]", formData.notes);
    }
    payload.append("expense[amount]", normalizeExpenseAmount(formData.amount));
    payload.append("expense[currency]", formData.currency);
    payload.append("expense[category_name]", trimmedCategory);
    payload.append("expense[expense_type]", formData.expenseType);

    if (formData.vendor.trim()) {
      payload.append("expense[vendor_name]", formData.vendor.trim());
    }

    receiptFiles.forEach(file => {
      payload.append("expense[receipts][]", file);
    });

    return payload;
  };

  const confirmDelete = () => {
    if (selectedExpense) {
      deleteMutation.mutate(selectedExpense.id);
    }
  };

  const handleSubmitAdd = () => {
    const submit = async () => {
      try {
        if (!formData.category.trim()) {
          toast.error(i18n.t("expenses.selectValidCategory"));

          return;
        }

        const payload = await buildExpensePayload();
        createMutation.mutate(payload);
      } catch {
        toast.error(i18n.t("expenses.failedToCreateExpense"));
      }
    };

    submit();
  };

  const handleSubmitEdit = () => {
    if (!selectedExpense) return;

    const submit = async () => {
      try {
        if (!formData.category.trim()) {
          toast.error(i18n.t("expenses.selectValidCategory"));

          return;
        }

        const payload = await buildExpensePayload();
        updateMutation.mutate({
          id: selectedExpense.id,
          data: payload,
        });
      } catch {
        toast.error(i18n.t("expenses.failedToUpdateExpense"));
      }
    };

    submit();
  };

  const getTypeBadge = (type: string) =>
    type === "business" ? (
      <Badge
        variant="outline"
        className="border-border bg-card text-xs text-card-foreground"
      >
        Business
      </Badge>
    ) : (
      <Badge
        variant="outline"
        className="border-border text-xs text-muted-foreground"
      >
        Personal
      </Badge>
    );

  const getStatusBadge = (status: Expense["status"]) =>
    status === "paid" ? (
      <Badge
        variant="outline"
        className="border-border bg-card text-card-foreground"
      >
        Paid
      </Badge>
    ) : status === "approved" ? (
      <Badge
        variant="outline"
        className="border-border bg-card text-card-foreground"
      >
        Approved
      </Badge>
    ) : status === "rejected" ? (
      <Badge
        variant="outline"
        className="border-border bg-card text-card-foreground"
      >
        Rejected
      </Badge>
    ) : (
      <Badge
        variant="outline"
        className="border-border bg-muted text-foreground"
      >
        Submitted
      </Badge>
    );

  const canManageReimbursements = ["admin", "owner", "book_keeper"].includes(
    companyRole || ""
  );
  const categories = data?.categories || [];
  const isCustomCategorySelected =
    customCategorySelected ||
    isCustomExpenseCategory(formData.category, categories);

  const selectedCategoryValue = isCustomCategorySelected
    ? "Other"
    : formData.category;

  const updateCategorySelection = (value: string) => {
    if (value === "Other") {
      setCustomCategorySelected(true);
      setFormData(current => ({
        ...current,
        category: isCustomExpenseCategory(current.category, categories)
          ? current.category
          : "",
      }));

      return;
    }

    setCustomCategorySelected(false);
    setFormData(current => ({
      ...current,
      category: value,
    }));
  };

  useEffect(() => {
    if (!data) return;

    setVisibleExpenses(data.expenses || []);
    setVisibleExpenseCount((data.expenses || []).length);
    setCurrentPage(data.paginationDetails?.page || 1);
    setTotalExpenseCount(data.paginationDetails?.total || data.expenses.length);
    setHasMoreExpenses(Boolean(data.paginationDetails?.next));
  }, [data]);

  useEffect(() => {
    if (isNewExpenseRoute) {
      handleAdd();
    }
  }, [isNewExpenseRoute, handleAdd]);

  const loadMoreExpenses = useCallback(async () => {
    if (isLoadingMore || !hasMoreExpenses) return;

    setIsLoadingMore(true);

    try {
      const nextPage = currentPage + 1;
      const nextData = await fetchExpenses(
        "all",
        nextPage,
        EXPENSES_BATCH_SIZE
      );

      setVisibleExpenses(previousExpenses => {
        const mergedExpenses = [...previousExpenses, ...nextData.expenses];
        const dedupedExpenses = new Map();

        mergedExpenses.forEach(expense => {
          if (!dedupedExpenses.has(expense.id)) {
            dedupedExpenses.set(expense.id, expense);
          }
        });

        return Array.from(dedupedExpenses.values());
      });

      setVisibleExpenseCount(previousCount =>
        Math.min(
          previousCount + nextData.expenses.length,
          nextData.paginationDetails.total
        )
      );
      setCurrentPage(nextData.paginationDetails.page);
      setTotalExpenseCount(nextData.paginationDetails.total);
      setHasMoreExpenses(Boolean(nextData.paginationDetails.next));
    } finally {
      setIsLoadingMore(false);
    }
  }, [currentPage, hasMoreExpenses, isLoadingMore]);

  const loadMoreExpensesRef = useInfiniteLoadTrigger({
    enabled: hasMoreExpenses,
    loading: isLoadingMore,
    onLoadMore: loadMoreExpenses,
  });

  const columns: ColumnDef<Expense>[] = [
    {
      accessorKey: "date",
      header: ({ column }) => (
        <Button
          variant="ghost"
          onClick={() => column.toggleSorting(column.getIsSorted() === "asc")}
          className="-ml-4"
        >
          <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
            Date
          </span>
          {column.getIsSorted() === "asc" ? (
            <ArrowUp size={14} className="ml-1" />
          ) : column.getIsSorted() === "desc" ? (
            <ArrowDown size={14} className="ml-1" />
          ) : null}
        </Button>
      ),
      cell: ({ row }) => {
        const date = dayjs(row.original.date, "YYYY-MM-DD", true);

        return (
          <span className="text-sm text-foreground">
            {date.isValid() ? date.format("MMM D, YYYY") : row.original.date}
          </span>
        );
      },
    },
    {
      accessorKey: "description",
      header: () => (
        <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
          Description
        </span>
      ),
      cell: ({ row }) => (
        <div>
          <p className="text-sm font-medium text-foreground">
            <HighlightedCell text={row.original.description} />
          </p>
          {row.original.notes && (
            <p className="mt-1 max-w-xs truncate text-xs text-muted-foreground">
              <HighlightedCell text={row.original.notes} />
            </p>
          )}
        </div>
      ),
    },
    ...(canManageReimbursements
      ? [
          {
            accessorKey: "createdBy",
            header: () => (
              <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
                Submitted by
              </span>
            ),
            cell: ({ row }: { row: { original: Expense } }) => (
              <span className="text-sm text-foreground">
                {row.original.createdBy ? (
                  <HighlightedCell text={row.original.createdBy} />
                ) : (
                  "—"
                )}
              </span>
            ),
          } as ColumnDef<Expense>,
        ]
      : []),
    {
      accessorKey: "category",
      header: () => (
        <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
          Category
        </span>
      ),
      cell: ({ row }) => {
        const category = findCategoryMeta(row.original.category);

        return (
          <div className="inline-flex items-center gap-2 rounded-full border border-border/70 bg-muted/70 px-2.5 py-1">
            <span
              className="flex h-5 w-5 items-center justify-center rounded-full"
              style={{
                backgroundColor: category.color,
                color: category.iconColor,
              }}
            >
              {category.icon}
            </span>
            <span className="text-sm text-foreground">
              <HighlightedCell text={category.label} />
            </span>
          </div>
        );
      },
    },
    {
      accessorKey: "vendor",
      header: () => (
        <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
          Vendor
        </span>
      ),
      cell: ({ row }) => (
        <span className="text-sm text-muted-foreground">
          {row.original.vendor ? (
            <HighlightedCell text={row.original.vendor} />
          ) : (
            "—"
          )}
        </span>
      ),
    },
    {
      accessorKey: "amount",
      sortingFn: (rowA, rowB) => {
        const [a, b] = [rowA, rowB].map(row => {
          const [integer, fraction = ""] = row.original.amount.split(".");

          return `${integer}.${fraction.padEnd(2, "0")}`;
        });
        const order = a.localeCompare(b, "en", { numeric: true });

        return a.startsWith("-") && b.startsWith("-") ? -order : order;
      },
      header: ({ column }) => (
        <Button
          variant="ghost"
          onClick={() => column.toggleSorting(column.getIsSorted() === "asc")}
          className="-ml-4"
        >
          <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
            Amount
          </span>
          {column.getIsSorted() === "asc" ? (
            <ArrowUp size={14} className="ml-1" />
          ) : column.getIsSorted() === "desc" ? (
            <ArrowDown size={14} className="ml-1" />
          ) : null}
        </Button>
      ),
      cell: ({ row }) => (
        <div className="text-sm font-semibold text-foreground">
          {currencyFormat(
            row.original.currency || baseCurrency,
            row.original.amount
          )}
        </div>
      ),
    },
    {
      accessorKey: "expenseType",
      header: () => (
        <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
          Type
        </span>
      ),
      cell: ({ row }) => getTypeBadge(row.original.expenseType),
    },
    {
      accessorKey: "status",
      header: () => (
        <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
          Status
        </span>
      ),
      cell: ({ row }) => getStatusBadge(row.original.status),
    },
    {
      id: "receipts",
      header: () => (
        <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground">
          Receipts
        </span>
      ),
      cell: ({ row }) => {
        const receipts = row.original.receipts || [];
        if (receipts.length === 0) {
          return <span className="text-sm text-muted-foreground">—</span>;
        }

        return (
          <Button
            variant="ghost"
            size="sm"
            className="text-muted-foreground hover:text-foreground"
            onClick={() => openReceiptsPreview(row.original)}
            aria-label={`View receipts for ${row.original.description}`}
          >
            <FileText size={16} className="mr-1" />
            {receipts.length}
          </Button>
        );
      },
    },
    {
      id: "actions",
      enableHiding: false,
      cell: ({ row }) => {
        const expense = row.original;
        if (expense.status === "paid" || expense.paidAt) return null;

        return (
          <DropdownMenu>
            <DropdownMenuTrigger asChild>
              <Button
                variant="ghost"
                className="h-8 w-8 p-0"
                aria-label={`Expense actions for ${expense.description}`}
              >
                <span className="sr-only">{i18n.t("openMenu")}</span>
                <DotsThree size={20} />
              </Button>
            </DropdownMenuTrigger>
            <DropdownMenuContent align="end">
              <DropdownMenuLabel>{i18n.t("actions")}</DropdownMenuLabel>
              <DropdownMenuItem onClick={() => handleEdit(expense)}>
                <PencilSimple size={16} className="mr-2" />
                Edit expense
              </DropdownMenuItem>
              {canManageReimbursements &&
                !expense.paidAt &&
                expense.status !== "paid" &&
                (expense.status !== "approved" || !expense.approvedAt) && (
                  <DropdownMenuItem
                    onClick={() => approveMutation.mutate(expense.id)}
                  >
                    <CheckCircle size={16} className="mr-2" />
                    {expense.status === "approved"
                      ? "Confirm approval"
                      : "Approve expense"}
                  </DropdownMenuItem>
                )}
              {canManageReimbursements &&
                expense.status !== "rejected" &&
                expense.status !== "paid" && (
                  <DropdownMenuItem
                    onClick={() => rejectMutation.mutate(expense.id)}
                  >
                    <XCircle size={16} className="mr-2" />
                    Reject expense
                  </DropdownMenuItem>
                )}
              {canManageReimbursements && expense.status === "approved" && (
                <DropdownMenuItem
                  onClick={() => markPaidMutation.mutate(expense.id)}
                >
                  <CheckCircle size={16} className="mr-2" />
                  Mark as paid
                </DropdownMenuItem>
              )}
              {expense.status !== "paid" && (
                <DropdownMenuItem
                  onClick={() => handleDelete(expense)}
                  className="text-destructive focus:text-destructive"
                >
                  <Trash size={16} className="mr-2" />
                  Delete expense
                </DropdownMenuItem>
              )}
            </DropdownMenuContent>
          </DropdownMenu>
        );
      },
    },
  ];

  if (isLoading) {
    return <Loader className="h-96" />;
  }

  if (error) {
    return (
      <div className="flex items-center justify-center h-96">
        <div className="text-center">
          <Receipt size={48} className="mx-auto mb-4 text-muted-foreground" />
          <p className="text-muted-foreground">
            {i18n.t("expenses.failedToLoadExpenses")}
          </p>
        </div>
      </div>
    );
  }

  const expenses = visibleExpenses;
  const summary = data?.summary;
  const summaryCurrency = summary?.baseCurrency || baseCurrency;
  const totalAmount = summary?.totalAmount || 0;
  const businessAmount = summary?.businessAmount || 0;
  const personalAmount = summary?.personalAmount || 0;
  const thisMonthCount = summary?.thisMonthCount ?? 0;
  const excludedCurrencyCount = summary?.excludedCurrencyCount || 0;
  const summaryCaption =
    excludedCurrencyCount > 0
      ? `${excludedCurrencyCount} non-${summaryCurrency} expenses excluded`
      : i18n.t("allTime");

  return (
    <div className="min-h-screen bg-background">
      <div className="mx-auto max-w-7xl px-4 py-8 sm:px-6 lg:px-8">
        <div className="mb-8">
          <div className="flex flex-col gap-4 md:flex-row md:items-center md:justify-between">
            <div>
              <p className="mt-1 text-sm text-muted-foreground">
                Track and manage your business expenses
              </p>
            </div>
            <Button onClick={handleAdd} size="sm">
              <Plus size={16} className="mr-2" />
              Add Expense
            </Button>
          </div>
        </div>

        {/* Stats Cards */}
        <div className="grid gap-4 md:grid-cols-4 mb-6">
          <Card className="border-border shadow-sm">
            <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
              <CardTitle className="text-sm font-medium text-muted-foreground">
                Total Expenses ({summaryCurrency})
              </CardTitle>
              <CurrencyDollar size={20} className="text-muted-foreground" />
            </CardHeader>
            <CardContent>
              <div className="text-2xl font-semibold text-foreground">
                {currencyFormat(summaryCurrency, totalAmount)}
              </div>
              <p className="mt-1 text-xs text-muted-foreground">
                {summaryCaption}
              </p>
            </CardContent>
          </Card>

          <Card className="border-border shadow-sm">
            <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
              <CardTitle className="text-sm font-medium text-muted-foreground">
                Business ({summaryCurrency})
              </CardTitle>
              <CheckCircle size={20} className="text-foreground" />
            </CardHeader>
            <CardContent>
              <div className="text-2xl font-semibold text-foreground">
                {currencyFormat(summaryCurrency, businessAmount)}
              </div>
              <p className="mt-1 text-xs text-muted-foreground">
                {i18n.t("expenses.businessExpenses")}
              </p>
            </CardContent>
          </Card>

          <Card className="border-border shadow-sm">
            <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
              <CardTitle className="text-sm font-medium text-muted-foreground">
                {i18n.t("expenses.personal")} ({summaryCurrency})
              </CardTitle>
              <XCircle size={20} className="text-muted-foreground" />
            </CardHeader>
            <CardContent>
              <div className="text-2xl font-semibold text-foreground">
                {currencyFormat(summaryCurrency, personalAmount)}
              </div>
              <p className="mt-1 text-xs text-muted-foreground">
                {i18n.t("expenses.personalExpenses")}
              </p>
            </CardContent>
          </Card>

          <Card className="border-border shadow-sm">
            <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
              <CardTitle className="text-sm font-medium text-muted-foreground">
                {i18n.t("thisMonth")}
              </CardTitle>
              <Calendar size={20} className="text-muted-foreground" />
            </CardHeader>
            <CardContent>
              <div className="text-2xl font-semibold text-foreground">
                {thisMonthCount}
              </div>
              <p className="mt-1 text-xs text-muted-foreground">
                {i18n.t("expenses.expenseEntries")}
              </p>
            </CardContent>
          </Card>
        </div>

        {/* Data Table */}
        <Card className="border-0 shadow-sm">
          <CardContent>
            {expenses.length > 0 ? (
              <>
                <DataTable
                  columns={columns}
                  data={expenses}
                  searchPlaceholder={i18n.t("expenses.searchExpenses")}
                  showPagination={false}
                  onFilteredRowCountChange={setFilteredExpenseCount}
                />
                <div className="flex flex-col items-center gap-2 pb-2 pt-4 text-sm text-muted-foreground">
                  <span>
                    {filteredExpenseCount !== null &&
                    filteredExpenseCount < visibleExpenseCount
                      ? i18n.t("expenses.viewingMatchingExpenses", {
                          filtered: filteredExpenseCount,
                          total: totalExpenseCount,
                        })
                      : i18n.t("expenses.showingOfTotal", {
                          visible: visibleExpenseCount,
                          total: totalExpenseCount,
                        })}
                  </span>
                  {hasMoreExpenses && !isLoadingMore && (
                    <span>{i18n.t("expenses.scrollToLoadMore")}</span>
                  )}
                  {hasMoreExpenses && !isLoadingMore && (
                    <div ref={loadMoreExpensesRef} className="h-8 w-full" />
                  )}
                  {isLoadingMore && (
                    <span>{i18n.t("expenses.loadingMoreExpenses")}</span>
                  )}
                  {!hasMoreExpenses &&
                    totalExpenseCount > 0 &&
                    (filteredExpenseCount === null ||
                      filteredExpenseCount >= visibleExpenseCount) && (
                      <span>{i18n.t("expenses.allExpensesLoaded")}</span>
                    )}
                </div>
              </>
            ) : (
              <div className="text-center py-12">
                <Receipt
                  size={48}
                  className="mx-auto mb-4 text-muted-foreground/70"
                />
                <p className="mb-4 text-muted-foreground">
                  {i18n.t("expenses.noExpensesRecorded")}
                </p>
                <Button variant="outline" onClick={handleAdd}>
                  <Plus size={20} className="mr-2" />
                  {i18n.t("expenses.submitFirstExpense")}
                </Button>
              </div>
            )}
          </CardContent>
        </Card>
      </div>

      {/* Add Expense Dialog */}
      <Dialog
        open={showAddDialog}
        onOpenChange={open => {
          if (isSaving) return;

          setShowAddDialog(open);
          if (!open && isNewExpenseRoute) {
            navigate("/expenses", { replace: true });
          }
        }}
      >
        <DialogContent className="sm:max-w-[500px]">
          <DialogHeader>
            <DialogTitle>{i18n.t("expenses.addNewExpense")}</DialogTitle>
            <DialogDescription>
              {i18n.t("expenses.enterExpenseDetails")}
            </DialogDescription>
          </DialogHeader>
          <fieldset disabled={isSaving} className="grid gap-4 py-4">
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="date" required className="text-right">
                {i18n.t("date")}
              </Label>
              <div className="col-span-3 relative" ref={addDatePickerRef}>
                <Input
                  id="date"
                  aria-required="true"
                  type="text"
                  readOnly
                  value={
                    formData.date ? dayjs(formData.date).format(dateFormat) : ""
                  }
                  onClick={() => setShowAddDatePicker(!showAddDatePicker)}
                  className="cursor-pointer"
                  placeholder={i18n.t("date")}
                />
                {showAddDatePicker && (
                  <div className="absolute z-50 mt-1">
                    <CustomDatePicker
                      date={toPickerDate(formData.date)}
                      visibility={showAddDatePicker}
                      wrapperRef={addDatePickerRef}
                      setVisibility={setShowAddDatePicker}
                      handleChange={date => {
                        setFormData({
                          ...formData,
                          date: dayjs(date).format("YYYY-MM-DD"),
                        });
                        setShowAddDatePicker(false);
                      }}
                    />
                  </div>
                )}
              </div>
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="description" required className="text-right">
                {i18n.t("description")}
              </Label>
              <Input
                id="description"
                aria-required="true"
                value={formData.description}
                onChange={e =>
                  setFormData({ ...formData, description: e.target.value })
                }
                className="col-span-3"
                placeholder={i18n.t("expenses.enterExpenseDescription")}
              />
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="amount" required className="text-right">
                {i18n.t("amount")}
              </Label>
              <Input
                id="amount"
                aria-required="true"
                type="text"
                inputMode="decimal"
                value={formData.amount}
                onChange={e =>
                  setFormData({ ...formData, amount: e.target.value })
                }
                className="col-span-3"
                placeholder="0.00"
              />
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="currency" required className="text-right">
                {i18n.t("currency")}
              </Label>
              <Select
                value={formData.currency}
                onValueChange={value =>
                  setFormData({ ...formData, currency: value })
                }
              >
                <SelectTrigger
                  id="currency"
                  aria-required="true"
                  className="col-span-3"
                >
                  <SelectValue placeholder={i18n.t("currency")} />
                </SelectTrigger>
                <SelectContent>
                  {EXPENSE_CURRENCY_OPTIONS.map(currency => (
                    <SelectItem key={currency} value={currency}>
                      {currency}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="category" required className="text-right">
                {i18n.t("expenses.category")}
              </Label>
              <Select
                value={selectedCategoryValue}
                onValueChange={updateCategorySelection}
              >
                <SelectTrigger
                  id="category"
                  aria-required="true"
                  className="col-span-3"
                >
                  <SelectValue
                    placeholder={i18n.t("expenses.selectCategory")}
                  />
                </SelectTrigger>
                <SelectContent>
                  {categories.map(category => (
                    <SelectItem key={category.name} value={category.name}>
                      <div className="flex items-center gap-2">
                        <span
                          className="flex h-5 w-5 items-center justify-center rounded-full"
                          style={{
                            backgroundColor: findCategoryMeta(category.name)
                              .color,
                            color: findCategoryMeta(category.name).iconColor,
                          }}
                        >
                          {findCategoryMeta(category.name).icon}
                        </span>
                        <span>{category.name}</span>
                      </div>
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            {selectedCategoryValue === "Other" && (
              <div className="grid grid-cols-4 items-center gap-4">
                <Label
                  htmlFor="custom-category"
                  required
                  className="text-right"
                >
                  {i18n.t("expenses.customCategory")}
                </Label>
                <Input
                  id="custom-category"
                  value={formData.category}
                  onChange={e =>
                    setFormData({ ...formData, category: e.target.value })
                  }
                  className="col-span-3"
                  placeholder={i18n.t("expenses.enterCustomCategory")}
                />
              </div>
            )}
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="vendor" className="text-right">
                {i18n.t("expenses.vendor")}
              </Label>
              <Input
                id="vendor"
                value={formData.vendor}
                onChange={e =>
                  setFormData({ ...formData, vendor: e.target.value })
                }
                className="col-span-3"
                placeholder={i18n.t("expenses.enterVendorName")}
              />
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="type" className="text-right">
                {i18n.t("type")}
              </Label>
              <Select
                value={formData.expenseType}
                onValueChange={value =>
                  setFormData({ ...formData, expenseType: value })
                }
              >
                <SelectTrigger className="col-span-3">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="business">
                    {i18n.t("expenses.business")}
                  </SelectItem>
                  <SelectItem value="personal">
                    {i18n.t("expenses.personal")}
                  </SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="notes" className="text-right">
                {i18n.t("notes")}
              </Label>
              <Textarea
                id="notes"
                value={formData.notes}
                onChange={e =>
                  setFormData({ ...formData, notes: e.target.value })
                }
                className="col-span-3"
                placeholder={i18n.t("expenses.optionalNotes")}
              />
            </div>
            <div className="grid grid-cols-4 items-start gap-4">
              <Label htmlFor="receipts" className="pt-2 text-right">
                {i18n.t("expenses.receipts")}
              </Label>
              <div className="col-span-3 space-y-3">
                <Input
                  id="receipts"
                  type="file"
                  multiple
                  accept={RECEIPT_ACCEPT}
                  onChange={handleReceiptFiles}
                />
                <p className="text-sm text-muted-foreground">
                  {i18n.t("expenses.receiptUploadHint")}
                </p>
                {receiptFiles.length > 0 && (
                  <div className="space-y-2 rounded-lg border border-border bg-muted/40 p-3">
                    {receiptFiles.map((file, index) => (
                      <div
                        key={`${file.name}-${index}`}
                        className="flex items-center justify-between gap-3 text-sm"
                      >
                        <span className="truncate text-foreground">
                          {file.name}
                        </span>
                        <Button
                          type="button"
                          size="sm"
                          variant="ghost"
                          onClick={() => removeReceiptFile(index)}
                        >
                          {i18n.t("remove")}
                        </Button>
                      </div>
                    ))}
                  </div>
                )}
              </div>
            </div>
          </fieldset>
          <DialogFooter>
            <Button
              variant="outline"
              disabled={isSaving}
              onClick={() => {
                setShowAddDialog(false);
                if (isNewExpenseRoute) {
                  navigate("/expenses", { replace: true });
                }
              }}
            >
              {i18n.t("cancel")}
            </Button>
            <Button
              onClick={handleSubmitAdd}
              disabled={
                !formData.description ||
                !hasAmount ||
                !formData.currency ||
                !formData.category ||
                isSaving
              }
            >
              {createMutation.isPending
                ? i18n.t("expenses.adding")
                : i18n.t("expenses.addExpense")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* Edit Expense Dialog */}
      <Dialog
        open={showEditDialog}
        onOpenChange={open => {
          if (!isSaving) setShowEditDialog(open);
        }}
      >
        <DialogContent className="sm:max-w-[500px]">
          <DialogHeader>
            <DialogTitle>{i18n.t("expenses.editExpense")}</DialogTitle>
            <DialogDescription>
              {i18n.t("expenses.updateExpenseDetails")}
            </DialogDescription>
          </DialogHeader>
          <fieldset disabled={isSaving} className="grid gap-4 py-4">
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-date" required className="text-right">
                {i18n.t("date")}
              </Label>
              <div className="col-span-3 relative" ref={editDatePickerRef}>
                <Input
                  id="edit-date"
                  aria-required="true"
                  type="text"
                  readOnly
                  value={
                    formData.date ? dayjs(formData.date).format(dateFormat) : ""
                  }
                  onClick={() => setShowEditDatePicker(!showEditDatePicker)}
                  className="cursor-pointer"
                  placeholder={i18n.t("date")}
                />
                {showEditDatePicker && (
                  <div className="absolute z-50 mt-1">
                    <CustomDatePicker
                      date={toPickerDate(formData.date)}
                      visibility={showEditDatePicker}
                      wrapperRef={editDatePickerRef}
                      setVisibility={setShowEditDatePicker}
                      handleChange={date => {
                        setFormData({
                          ...formData,
                          date: dayjs(date).format("YYYY-MM-DD"),
                        });
                        setShowEditDatePicker(false);
                      }}
                    />
                  </div>
                )}
              </div>
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-description" required className="text-right">
                {i18n.t("description")}
              </Label>
              <Input
                id="edit-description"
                aria-required="true"
                value={formData.description}
                onChange={e =>
                  setFormData({ ...formData, description: e.target.value })
                }
                className="col-span-3"
                placeholder={i18n.t("expenses.enterExpenseDescription")}
              />
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-amount" required className="text-right">
                {i18n.t("amount")}
              </Label>
              <Input
                id="edit-amount"
                aria-required="true"
                type="text"
                inputMode="decimal"
                value={formData.amount}
                onChange={e =>
                  setFormData({ ...formData, amount: e.target.value })
                }
                className="col-span-3"
                placeholder="0.00"
              />
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-currency" required className="text-right">
                {i18n.t("currency")}
              </Label>
              <Select
                value={formData.currency}
                onValueChange={value =>
                  setFormData({ ...formData, currency: value })
                }
              >
                <SelectTrigger
                  id="edit-currency"
                  aria-required="true"
                  className="col-span-3"
                >
                  <SelectValue placeholder={i18n.t("currency")} />
                </SelectTrigger>
                <SelectContent>
                  {EXPENSE_CURRENCY_OPTIONS.map(currency => (
                    <SelectItem key={currency} value={currency}>
                      {currency}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-category" required className="text-right">
                {i18n.t("expenses.category")}
              </Label>
              <Select
                value={selectedCategoryValue}
                onValueChange={updateCategorySelection}
              >
                <SelectTrigger
                  id="edit-category"
                  aria-required="true"
                  className="col-span-3"
                >
                  <SelectValue
                    placeholder={i18n.t("expenses.selectCategory")}
                  />
                </SelectTrigger>
                <SelectContent>
                  {categories.map(category => (
                    <SelectItem key={category.name} value={category.name}>
                      <div className="flex items-center gap-2">
                        <span
                          className="flex h-5 w-5 items-center justify-center rounded-full"
                          style={{
                            backgroundColor: findCategoryMeta(category.name)
                              .color,
                            color: findCategoryMeta(category.name).iconColor,
                          }}
                        >
                          {findCategoryMeta(category.name).icon}
                        </span>
                        <span>{category.name}</span>
                      </div>
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            {selectedCategoryValue === "Other" && (
              <div className="grid grid-cols-4 items-center gap-4">
                <Label htmlFor="edit-custom-category" className="text-right">
                  {i18n.t("expenses.customCategory")}
                </Label>
                <Input
                  id="edit-custom-category"
                  value={formData.category}
                  onChange={e =>
                    setFormData({ ...formData, category: e.target.value })
                  }
                  className="col-span-3"
                  placeholder={i18n.t("expenses.enterCustomCategory")}
                />
              </div>
            )}
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-vendor" className="text-right">
                {i18n.t("expenses.vendor")}
              </Label>
              <Input
                id="edit-vendor"
                value={formData.vendor}
                onChange={e =>
                  setFormData({ ...formData, vendor: e.target.value })
                }
                className="col-span-3"
                placeholder={i18n.t("expenses.enterVendorName")}
              />
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-type" className="text-right">
                {i18n.t("type")}
              </Label>
              <Select
                value={formData.expenseType}
                onValueChange={value =>
                  setFormData({ ...formData, expenseType: value })
                }
              >
                <SelectTrigger className="col-span-3">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="business">
                    {i18n.t("expenses.business")}
                  </SelectItem>
                  <SelectItem value="personal">
                    {i18n.t("expenses.personal")}
                  </SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="grid grid-cols-4 items-center gap-4">
              <Label htmlFor="edit-notes" className="text-right">
                {i18n.t("notes")}
              </Label>
              <Textarea
                id="edit-notes"
                value={formData.notes}
                onChange={e =>
                  setFormData({ ...formData, notes: e.target.value })
                }
                className="col-span-3"
                placeholder={i18n.t("expenses.optionalNotes")}
              />
            </div>
            <div className="grid grid-cols-4 items-start gap-4">
              <Label htmlFor="edit-receipts" className="pt-2 text-right">
                {i18n.t("expenses.receipts")}
              </Label>
              <div className="col-span-3 space-y-3">
                {selectedExpense?.receipts?.length ? (
                  <Button
                    type="button"
                    variant="outline"
                    size="sm"
                    onClick={() => openReceiptsPreview(selectedExpense)}
                  >
                    {i18n.t("expenses.viewExistingReceipts", {
                      count: selectedExpense.receipts.length,
                    })}
                  </Button>
                ) : null}
                <Input
                  id="edit-receipts"
                  type="file"
                  multiple
                  accept={RECEIPT_ACCEPT}
                  onChange={handleReceiptFiles}
                />
                <p className="text-sm text-muted-foreground">
                  {i18n.t("expenses.receiptUploadHint")}
                </p>
                {receiptFiles.length > 0 && (
                  <div className="space-y-2 rounded-lg border border-border bg-muted/40 p-3">
                    {receiptFiles.map((file, index) => (
                      <div
                        key={`${file.name}-${index}`}
                        className="flex items-center justify-between gap-3 text-sm"
                      >
                        <span className="truncate text-foreground">
                          {file.name}
                        </span>
                        <Button
                          type="button"
                          size="sm"
                          variant="ghost"
                          onClick={() => removeReceiptFile(index)}
                        >
                          {i18n.t("remove")}
                        </Button>
                      </div>
                    ))}
                  </div>
                )}
              </div>
            </div>
          </fieldset>
          <DialogFooter>
            <Button
              variant="outline"
              disabled={isSaving}
              onClick={() => setShowEditDialog(false)}
            >
              {i18n.t("cancel")}
            </Button>
            <Button
              onClick={handleSubmitEdit}
              disabled={
                !formData.description ||
                !hasAmount ||
                !formData.currency ||
                !formData.category ||
                isSaving
              }
            >
              {updateMutation.isPending
                ? i18n.t("expenses.saving")
                : i18n.t("expenses.saveChanges")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* Delete Expense Dialog */}
      <Dialog open={showDeleteDialog} onOpenChange={setShowDeleteDialog}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{i18n.t("expenses.deleteExpense")}</DialogTitle>
            <DialogDescription>
              {i18n.t("expenses.deleteExpenseConfirmUndone")}
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => setShowDeleteDialog(false)}
            >
              {i18n.t("cancel")}
            </Button>
            <Button
              variant="destructive"
              onClick={confirmDelete}
              disabled={deleteMutation.isPending}
            >
              {deleteMutation.isPending
                ? i18n.t("expenses.deleting")
                : i18n.t("delete")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <ReceiptPreviewDialog
        open={showReceiptsDialog}
        onOpenChange={setShowReceiptsDialog}
        expense={selectedExpense}
      />
    </div>
  );
};

export default ExpensesTable;
