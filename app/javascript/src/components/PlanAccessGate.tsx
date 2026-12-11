import React from "react";

import Loader from "common/Loader";
import { Alert, AlertDescription, AlertTitle } from "components/ui/alert";
import { Button } from "components/ui/button";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "components/ui/card";
import { useUserContext } from "context/UserContext";
import { i18n } from "../i18n";
import { Navigate, useNavigate } from "react-router-dom";

import { getStoredCompany, hasProAccess } from "../lib/planAccess";

type PlanAccessGateProps = {
  children: React.ReactNode;
  feature: string;
};

const FEATURE_KEYS = new Set(["analytics", "reports", "audit", "sso", "seats"]);

const PlanAccessGate: React.FC<PlanAccessGateProps> = ({
  children,
  feature,
}) => {
  const { company, companyRole, isAdminUser, loading } = useUserContext();
  const navigate = useNavigate();
  const effectiveCompany = company || getStoredCompany();

  if (loading && (!effectiveCompany || !companyRole)) {
    return <Loader className="h-screen" />;
  }

  if (!hasProAccess(effectiveCompany)) {
    if (isAdminUser) {
      return <Navigate replace to={`/settings/billing?feature=${feature}`} />;
    }

    const title = FEATURE_KEYS.has(feature)
      ? i18n.t(`billingSettings.featureGate.${feature}Title`)
      : i18n.t("billingSettings.featureGate.analyticsTitle");

    const description = FEATURE_KEYS.has(feature)
      ? i18n.t(`billingSettings.featureGate.${feature}Description`)
      : i18n.t("billingSettings.featureGate.analyticsDescription");

    return (
      <div className="mx-auto flex min-h-[60vh] w-full max-w-xl items-center justify-center p-4 sm:p-6">
        <Card className="w-full">
          <CardHeader>
            <CardTitle>{title}</CardTitle>
            <CardDescription>{description}</CardDescription>
          </CardHeader>
          <CardContent className="space-y-4">
            <Alert>
              <AlertTitle>Pro subscription required</AlertTitle>
              <AlertDescription>
                Ask a workspace owner or administrator to upgrade this workspace
                to Pro to unlock this feature.
              </AlertDescription>
            </Alert>
            <Button
              type="button"
              variant="outline"
              onClick={() => navigate("/time-tracking")}
            >
              Back to Time Tracking
            </Button>
          </CardContent>
        </Card>
      </div>
    );
  }

  return <>{children}</>;
};

export default PlanAccessGate;
