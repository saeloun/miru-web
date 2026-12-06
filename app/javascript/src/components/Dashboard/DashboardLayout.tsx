import React, { useMemo, useState, useEffect, useRef } from "react";
import { cn } from "../../lib/utils";
import Sidebar from "./Sidebar";
import MiruLogoSVG from "../../../images/miru-logo.svg";
import {
  List,
  X,
  Timer,
  Receipt,
  UsersThree,
  Briefcase,
  Wallet,
  Users,
  ChartLine,
  Calendar,
  Gear,
  Buildings,
  User,
  House,
  CurrencyCircleDollar,
  Tree,
  SignOut,
} from "phosphor-react";
import { useLocation } from "react-router-dom";
import { useUserContext } from "context/UserContext";
import { logoutApi, WorkspaceApi } from "apis/api";
import { Toastr } from "StyledComponents";
import ThemeToggle from "../../common/ThemeToggle";
import useThemeMode from "../../common/useThemeMode";
import { hasProAccess } from "../../lib/planAccess";
import { hasPayrollReviewAccess } from "../../lib/payrollAccess";
import { hasEmployeeRecordsAccess } from "../../lib/employeeRecordsAccess";
import { t } from "../../i18n";
import CompactLocaleSwitcher from "../common/CompactLocaleSwitcher";
import TrialBanner from "../common/TrialBanner";
import DashboardTimerControl from "./DashboardTimerControl";
import { clearStoredTimerState } from "../../utils/timeTrackingTimer";

interface DashboardLayoutProps {
  children: React.ReactNode;
  className?: string;
}

const DashboardLayout: React.FC<DashboardLayoutProps> = ({
  children,
  className,
}) => {
  const [sidebarCollapsed, setSidebarCollapsed] = useState(false);
  const [mobileOpen, setMobileOpen] = useState(false);
  const [workspaces, setWorkspaces] = useState<any[]>([]);
  const location = useLocation();
  const { companyRole, user, company, avatarUrl, locale } = useUserContext();

  useEffect(() => {
    if (!user?.id) {
      setWorkspaces([]);

      return;
    }

    let cancelled = false;

    const fetchWorkspaces = async () => {
      try {
        const response = await WorkspaceApi.get();
        if (!cancelled) {
          setWorkspaces(response.data.workspaces || []);
        }
      } catch {
        // Keep existing workspaces on transient failure
      }
    };

    fetchWorkspaces();

    return () => {
      cancelled = true;
    };
  }, [user?.id, user?.current_workspace_id]);

  const employeeRecordsEnabled = hasEmployeeRecordsAccess(
    company,
    user,
    companyRole
  );

  const payrollEnabled = hasPayrollReviewAccess(
    company,
    user?.current_workspace_id,
    companyRole
  );
  const themeMode = useThemeMode();
  const logoStyle = useMemo(
    () => ({
      filter: themeMode === "dark" ? "brightness(0) invert(1)" : "none",
    }),
    [themeMode]
  );

  const navigationGroups = [
    {
      title: t("sidebar.main"),
      items: [
        {
          label: "Payroll review",
          href: "/payroll",
          icon: Wallet,
          roles: ["admin", "owner", "book_keeper"],
        },
        {
          label: t("nav.dashboard"),
          href: "/dashboard",
          icon: House,
          roles: ["admin", "owner", "book_keeper"],
        },
        {
          label: t("nav.timeTracking"),
          href: "/time-tracking",
          icon: Timer,
          roles: ["admin", "owner", "employee"],
        },
        {
          label: t("nav.clients"),
          href: "/clients",
          icon: UsersThree,
          roles: ["admin", "owner"],
        },
        {
          label: t("nav.projects"),
          href: "/projects",
          icon: Briefcase,
          roles: ["admin", "owner", "employee"],
        },
        {
          label: t("nav.team"),
          href: "/team",
          icon: Users,
          roles: ["admin", "owner"],
        },
        {
          label: t("nav.invoices"),
          href: "/invoices",
          icon: Receipt,
          roles: ["admin", "owner", "book_keeper", "client"],
        },
        {
          label: t("nav.payments"),
          href: "/payments",
          icon: Wallet,
          roles: ["admin", "owner", "book_keeper"],
        },
        {
          label: t("nav.reports"),
          href: "/reports",
          icon: ChartLine,
          roles: ["admin", "owner", "book_keeper"],
        },
        {
          label: "Analytics",
          href: "/analytics",
          icon: ChartLine,
          roles: ["admin", "owner", "manager", "book_keeper", "employee"],
        },
        {
          label: t("nav.expenses"),
          href: "/expenses",
          icon: CurrencyCircleDollar,
          roles: ["admin", "owner", "book_keeper", "employee"],
        },
        {
          label: t("salarySlips.title"),
          href: "/salary-slips",
          icon: Receipt,
          roles: ["admin", "owner", "book_keeper", "employee", "manager"],
        },
        {
          label: t("agreements.title"),
          href: "/agreements",
          icon: Receipt,
          roles: ["admin", "owner"],
        },
        {
          label: "Signed documents",
          href: "/signed-documents",
          icon: Receipt,
          roles: [
            "admin",
            "owner",
            "book_keeper",
            "employee",
            "manager",
            "client",
          ],
        },
        {
          label: t("taxDeclarations.title"),
          href: "/tax-declarations",
          icon: Receipt,
          roles: ["admin", "owner", "book_keeper", "employee", "manager"],
        },
        {
          label: t("consultantPayroll.title"),
          href: "/consultant-payroll",
          icon: Receipt,
          roles: ["admin", "owner"],
        },
      ],
    },
    {
      title: t("sidebar.organization"),
      items: [
        {
          label: "Hiring",
          href: "/hiring",
          icon: UsersThree,
          roles: ["admin", "owner"],
        },
        {
          label: "Assignment reviews",
          href: "/assignment-reviews",
          icon: UsersThree,
          roles: ["admin", "owner", "manager", "employee", "book_keeper"],
        },
        {
          label: "Interview handover",
          href: "/interview-reviews",
          icon: UsersThree,
          roles: ["admin", "owner", "manager", "employee", "book_keeper"],
        },
        {
          label: "Interview feedback",
          href: "/interview-feedback",
          icon: UsersThree,
          roles: ["admin", "owner", "manager", "employee", "book_keeper"],
        },
        {
          label: t("sidebar.holidayCalendar"),
          href: "/settings/holidays",
          icon: Calendar,
          roles: ["admin", "owner", "employee"],
        },
        {
          label: t("sidebar.companySettings"),
          href: "/settings/organization",
          icon: Buildings,
          roles: ["admin", "owner"],
        },
        {
          label: t("sidebar.paymentSettings"),
          href: "/settings/payment",
          icon: Wallet,
          roles: ["admin", "owner"],
        },
        {
          label: t("sidebar.billing"),
          href: "/settings/billing",
          icon: Wallet,
          roles: ["admin", "owner"],
        },
      ],
    },
    {
      title: t("sidebar.personalSettings"),
      items: [
        { label: t("sidebar.profile"), href: "/settings/profile", icon: User },
        {
          label: t("employeeRecords.title"),
          href: "/settings/employee-records",
          icon: Briefcase,
        },
        {
          label: t("settings.labels.preferences"),
          href: "/settings/preferences",
          icon: Gear,
          roles: ["admin", "owner", "book_keeper", "employee"],
        },
        {
          label: t("sidebar.devices"),
          href: "/settings/devices",
          icon: Buildings,
          roles: ["admin", "owner"],
        },
        {
          label: t("sidebar.myLeaves"),
          href: "/settings/leaves",
          icon: Tree,
          roles: ["admin", "owner", "employee"],
        },
        {
          label: t("sidebar.bankTaxInfo"),
          href: "/settings/bank-info",
          icon: CurrencyCircleDollar,
          roles: ["admin", "owner"],
        },
      ],
    },
  ];

  const filterNavigationGroup = group => ({
    ...group,
    items: group.items
      .filter(item => !item.roles || item.roles.includes(companyRole))
      .filter(
        item =>
          item.href !== "/settings/employee-records" || employeeRecordsEnabled
      )
      .filter(
        item =>
          !["/payroll", "/consultant-payroll"].includes(item.href) ||
          payrollEnabled
      )
      .map(item =>
        ["/reports", "/analytics"].includes(item.href) && !hasProAccess(company)
          ? {
              ...item,
              href: `/settings/billing?feature=${item.href.slice(1)}`,
            }
          : item
      ),
  });

  // prettier-ignore
  const filteredNavigation = useMemo(
    () => navigationGroups.map(filterNavigationGroup),
    [companyRole, company?.pro_access, locale, payrollEnabled, employeeRecordsEnabled]
  );

  const pageTitle = useMemo(() => {
    if (location.pathname.endsWith("/employee-records")) {
      return t("employeeRecords.title");
    }

    const navItems = filteredNavigation.flatMap(group => group.items);
    const currentParams = new URLSearchParams(location.search);
    const exactQueryMatch = navItems.find(navItem => {
      if (!navItem.href.includes("?")) {
        return false;
      }

      const [hrefPath, hrefQuery = ""] = navItem.href.split("?");
      if (location.pathname !== hrefPath) {
        return false;
      }

      const hrefParams = new URLSearchParams(hrefQuery);

      return Array.from(hrefParams.entries()).every(
        ([key, value]) => currentParams.get(key) === value
      );
    });

    if (exactQueryMatch) {
      return exactQueryMatch.label;
    }

    const item = navItems.find(
      navItem =>
        !navItem.href.includes("?") &&
        location.pathname.startsWith(navItem.href)
    );

    return item?.label || t("nav.dashboard");
  }, [location.pathname, location.search, filteredNavigation]);

  const initialTitleRef = useRef(document.title);

  useEffect(() => {
    const originalTitle = initialTitleRef.current;

    return () => {
      document.title = originalTitle;
    };
  }, []);

  useEffect(() => {
    document.title = pageTitle
      ? `${pageTitle} | Miru`
      : initialTitleRef.current;
  }, [pageTitle]);

  const handleLogout = async () => {
    try {
      await logoutApi({ skipErrorToast: true });
      clearStoredTimerState();
      window.location.href = "/";
    } catch (error) {
      clearStoredTimerState();
      console.error("Logout failed:", error);
      Toastr.error(t("somethingWentWrong"));
    }
  };

  useEffect(() => {
    const handleClickOutside = (event: MouseEvent) => {
      if (mobileOpen && !(event.target as Element).closest(".mobile-sidebar")) {
        setMobileOpen(false);
      }
    };

    document.addEventListener("mousedown", handleClickOutside);

    return () => document.removeEventListener("mousedown", handleClickOutside);
  }, [mobileOpen]);

  // prettier-ignore
  const mobileSidebarClasses = cn("mobile-sidebar fixed inset-y-0 left-0 z-30 w-64 transform transition-transform lg:hidden", mobileOpen ? "translate-x-0" : "-translate-x-full");
  // prettier-ignore
  const desktopSidebarClasses = cn("hidden transition-all duration-300 lg:fixed lg:inset-y-0 lg:left-0 lg:z-10 lg:block lg:border-r lg:border-border lg:bg-card", sidebarCollapsed ? "lg:w-16" : "lg:w-64");

  return (
    <div
      className={cn(
        "min-h-screen bg-background text-foreground overflow-x-hidden",
        className
      )}
    >
      {mobileOpen && (
        <div
          className="fixed inset-0 z-20 bg-black/50 backdrop-blur-sm lg:hidden"
          onClick={() => setMobileOpen(false)}
        />
      )}

      <div className={mobileSidebarClasses}>
        <div className="h-full border-r border-border bg-card">
          <div className="flex items-center justify-between border-b border-border p-4">
            <div className="flex items-center gap-3">
              <img
                src={MiruLogoSVG}
                alt="Miru"
                className="h-6 w-6"
                style={logoStyle}
              />
              <span className="font-semibold text-foreground">Miru</span>
            </div>
            <button
              onClick={() => setMobileOpen(false)}
              className="rounded-md p-2 transition-colors hover:bg-accent"
            >
              <X size={16} weight="light" />
            </button>
          </div>
          <div className="p-4">
            <Sidebar
              navigationGroups={filteredNavigation}
              isCollapsed={false}
              workspaces={workspaces}
              user={{
                id: user?.id,
                name:
                  `${user?.first_name || ""} ${user?.last_name || ""}`.trim() ||
                  user?.email ||
                  "User",
                email: user?.email || "",
                avatar: avatarUrl || user?.avatar_url || "",
                currentWorkspaceId: user?.current_workspace_id,
              }}
            />
          </div>
        </div>
      </div>

      <aside className={desktopSidebarClasses}>
        <Sidebar
          navigationGroups={filteredNavigation}
          isCollapsed={sidebarCollapsed}
          workspaces={workspaces}
          logo={
            <button
              onClick={() => setSidebarCollapsed(!sidebarCollapsed)}
              className="flex w-full items-center gap-3 rounded-lg p-2 transition-colors hover:bg-accent"
              title={
                sidebarCollapsed ? t("sidebar.expand") : t("sidebar.collapse")
              }
            >
              <img
                src={MiruLogoSVG}
                alt="Miru"
                className="h-6 w-6"
                style={logoStyle}
              />
              {!sidebarCollapsed && (
                <div className="text-left">
                  <span className="font-semibold text-foreground">Miru</span>
                </div>
              )}
            </button>
          }
          user={{
            id: user?.id,
            name:
              `${user?.first_name || ""} ${user?.last_name || ""}`.trim() ||
              user?.email ||
              "User",
            email: user?.email || "",
            avatar: avatarUrl || user?.avatar_url || "",
            currentWorkspaceId: user?.current_workspace_id,
          }}
        />
      </aside>

      <div
        className={cn(
          "transition-all duration-300 min-w-0 overflow-x-hidden",
          sidebarCollapsed ? "lg:ml-16" : "lg:ml-64"
        )}
      >
        <header className="sticky top-0 z-10 border-b border-border bg-background/90 backdrop-blur">
          <div className="flex items-center justify-between gap-3 px-3 py-3 sm:px-4 sm:py-4 md:px-6 lg:px-8">
            <div className="flex items-center gap-3 min-w-0">
              <button
                aria-label={t("openMenu")}
                onClick={() => setMobileOpen(true)}
                className="rounded-lg border border-border bg-card p-2.5 shadow-sm transition-colors hover:bg-accent lg:hidden shrink-0"
              >
                <List size={20} weight="light" />
              </button>
              <h1 className="text-base sm:text-lg font-semibold text-foreground lg:text-xl truncate">
                {pageTitle}
              </h1>
            </div>
            <div className="flex items-center gap-1.5 sm:gap-2 shrink-0">
              <div className="hidden md:block">
                <DashboardTimerControl />
              </div>
              <CompactLocaleSwitcher />
              <ThemeToggle compact />
              <button
                type="button"
                aria-label={t("nav.logout")}
                onClick={handleLogout}
                className="inline-flex items-center rounded-lg border border-border bg-card p-2 sm:px-3 sm:py-2 text-sm text-foreground transition hover:bg-accent"
              >
                <SignOut size={16} aria-hidden="true" />
              </button>
            </div>
          </div>
        </header>

        <main className="px-4 pb-8 pt-4 lg:px-8 w-full min-w-0 overflow-x-hidden">
          <TrialBanner />
          {children}
        </main>
      </div>
    </div>
  );
};

export default DashboardLayout;
