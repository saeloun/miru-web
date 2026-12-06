import React, { useEffect, useState } from "react";

import { Formik, Form, FormikProps } from "formik";
import PhoneInput from "react-phone-number-input";
import flags from "react-phone-number-input/flags";
import "react-phone-number-input/style.css";
import worldCountries from "world-countries";
import { clientApi } from "apis/api";
import { motion } from "framer-motion";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "../../ui/select";
import { Input } from "../../ui/input";
import { Label } from "../../ui/label";
import { Button } from "../../ui/button";
import { Switch } from "../../ui/switch";
import { useUserContext } from "../../../context/UserContext";

import { clientSchema, getInitialvalues } from "./formValidationSchema";
import UploadLogo from "./UploadLogo";
import AgreementDetailsFields from "./AgreementDetailsFields";
import {
  disableBtn,
  formatFormData,
  getMissingRequiredClientFields,
  getRequiredClientFieldLabels,
} from "./utils";
import type { ClientFormValues as FormValues } from "./types";

import { currencyListOptions } from "../../OrganizationSetup/FinancialDetailsForm/utils";
import { i18n } from "../../../i18n";

const ClientEditor = ({
  client,
  clientLogoUrl,
  handleDeleteLogo,
  setClientLogoUrl,
  setClientLogo,
  clientData,
  formType = "new",
  setClientData,
  setnewClient,
  clientLogo,
  setShowEditDialog,
  submitting,
  setSubmitting,
  fetchDetails,
}: ClientEditorProps) => {
  const [fileUploadError, setFileUploadError] = useState<string>("");
  const [countries, setCountries] = useState([]);
  const { isAdminUser } = useUserContext();

  const assignCountries = async allCountries => {
    const countryData = await allCountries.map(country => ({
      value: country?.cca2 && country.cca2,
      label: country.name.common,
      code: country?.cca2 && country?.cca2,
    }));
    setCountries(countryData);
  };

  useEffect(() => {
    assignCountries(worldCountries);
  }, []);

  const handleSubmit = async values => {
    setSubmitting(true);
    const formData = new FormData();
    formatFormData(
      formData,
      values,
      formType === "new",
      client,
      clientLogo,
      clientLogoUrl
    );
    if (formType === "new") {
      try {
        const res = await clientApi.create(formData);
        setClientData([...clientData, { ...res.data.client, minutes: 0 }]);
        setSubmitting(false);
        setnewClient(false);
      } catch {
        setSubmitting(false);
      }
    } else {
      try {
        await clientApi.update(client.id, formData);
        setSubmitting(false);
        setShowEditDialog(false);
        fetchDetails();
      } catch {
        setSubmitting(false);
      }
    }
  };

  return (
    <Formik
      initialValues={getInitialvalues(client)}
      validationSchema={clientSchema}
      onSubmit={handleSubmit}
    >
      {(props: FormikProps<FormValues>) => {
        const {
          touched,
          errors,
          setFieldValue,
          values,
          handleChange,
          handleBlur,
        } = props;

        const fieldLabels = getRequiredClientFieldLabels();

        const missingRequiredFields = getMissingRequiredClientFields(
          values
        ).map(key => fieldLabels[key]);

        return (
          <Form className="space-y-4">
            {/* Logo Upload */}
            <div className="space-y-2">
              <UploadLogo
                clientLogoUrl={clientLogoUrl}
                formType={formType}
                handleDeleteLogo={handleDeleteLogo}
                setClientLogo={setClientLogo}
                setClientLogoUrl={setClientLogoUrl}
                setFileUploadError={setFileUploadError}
              />
              {fileUploadError && (
                <p className="mt-2 text-center text-xs text-red-600">
                  {fileUploadError}
                </p>
              )}
            </div>
            {/* Name Field */}
            <motion.div
              className="space-y-2"
              initial={{ opacity: 0, y: 20 }}
              animate={{ opacity: 1, y: 0 }}
              transition={{ duration: 0.3, delay: 0 }}
            >
              <Label htmlFor="name" required>
                {i18n.t("name")}
              </Label>
              <Input
                autoFocus
                id="name"
                aria-required="true"
                name="name"
                value={values.name}
                onChange={handleChange}
                onBlur={handleBlur}
                className={errors.name && touched.name ? "border-red-500" : ""}
              />
              {errors.name && touched.name && (
                <p className="text-xs text-red-600">{errors.name}</p>
              )}
            </motion.div>
            <div className="space-y-2">
              <Label htmlFor="email">{i18n.t("email")}</Label>
              <Input
                id="email"
                name="email"
                type="email"
                value={values.email}
                onChange={handleChange}
                onBlur={handleBlur}
                className={
                  errors.email && touched.email ? "border-red-500" : ""
                }
              />
              {errors.email && touched.email && (
                <p className="text-xs text-red-600">{errors.email}</p>
              )}
            </div>
            <div className="space-y-2">
              <Label htmlFor="ein">{i18n.t("organization.ein")}</Label>
              <Input
                id="ein"
                name="ein"
                value={values.ein}
                onChange={handleChange}
                onBlur={handleBlur}
                className={errors.ein && touched.ein ? "border-red-500" : ""}
              />
              {errors.ein && touched.ein && (
                <p className="text-xs text-red-600">{errors.ein}</p>
              )}
            </div>
            {/* Phone Field */}
            <div className="space-y-2">
              <Label htmlFor="phone">{i18n.t("phone")}</Label>
              <div className="relative">
                <PhoneInput
                  className="flex h-10 w-full rounded-md border border-input bg-background px-3 py-2 text-sm"
                  flags={flags}
                  id="phone"
                  name="phone"
                  limitMaxLength
                  value={values.phone}
                  onChange={phone => setFieldValue("phone", phone)}
                />
              </div>
              {errors.phone && touched.phone && (
                <p className="text-xs text-red-600">{errors.phone}</p>
              )}
            </div>
            <AgreementDetailsFields />
            {/* Address Line 1 */}
            <div className="space-y-2">
              <Label htmlFor="address1" required>
                {i18n.t("clients.addressLine1")}
              </Label>
              <Input
                id="address1"
                aria-required="true"
                name="address1"
                value={values.address1}
                onChange={handleChange}
                onBlur={handleBlur}
                className={
                  errors.address1 && touched.address1 ? "border-red-500" : ""
                }
              />
              {errors.address1 && touched.address1 && (
                <p className="text-xs text-red-600">{errors.address1}</p>
              )}
            </div>
            {/* Address Line 2 */}
            <div className="space-y-2">
              <Label htmlFor="address2">{i18n.t("clients.addressLine2")}</Label>
              <Input
                id="address2"
                name="address2"
                value={values.address2}
                onChange={handleChange}
                onBlur={handleBlur}
                className={
                  errors.address2 && touched.address2 ? "border-red-500" : ""
                }
              />
              {errors.address2 && touched.address2 && (
                <p className="text-xs text-red-600">{errors.address2}</p>
              )}
            </div>
            {/* Country and State Row */}
            <div className="grid grid-cols-2 gap-4">
              {/* Country */}
              <div className="space-y-2">
                <Label htmlFor="country" required>
                  {i18n.t("country")}
                </Label>
                <Select
                  value={values.country?.value || ""}
                  onValueChange={value => {
                    const selectedCountry = countries.find(
                      (c: any) => c.value === value
                    );
                    setFieldValue("country", selectedCountry || null);
                    setFieldValue("state", "");
                    setFieldValue("city", "");
                    setFieldValue("zipcode", "");
                  }}
                >
                  <SelectTrigger
                    id="country"
                    aria-required="true"
                    className={
                      errors.country && touched.country ? "border-red-500" : ""
                    }
                  >
                    <SelectValue
                      placeholder={i18n.t("clients.selectCountry")}
                    />
                  </SelectTrigger>
                  <SelectContent>
                    {countries.map((country: any) => (
                      <SelectItem key={country.value} value={country.value}>
                        {country.label}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
                {errors.country && touched.country && (
                  <p className="text-xs text-red-600">{errors.country}</p>
                )}
              </div>
              {/* State */}
              <div className="space-y-2">
                <Label htmlFor="state" required>
                  {i18n.t("state")}
                </Label>
                <Input
                  id="state"
                  aria-required="true"
                  name="state"
                  value={values.state}
                  onChange={handleChange}
                  onBlur={handleBlur}
                  className={
                    errors.state && touched.state ? "border-red-500" : ""
                  }
                />
                {errors.state && touched.state && (
                  <p className="text-xs text-red-600">{errors.state}</p>
                )}
              </div>
            </div>
            {/* City and Zipcode Row */}
            <div className="grid grid-cols-2 gap-4">
              {/* City */}
              <div className="space-y-2">
                <Label htmlFor="city" required>
                  {i18n.t("city")}
                </Label>
                <Input
                  id="city"
                  aria-required="true"
                  name="city"
                  value={values.city}
                  onChange={handleChange}
                  onBlur={handleBlur}
                  className={
                    errors.city && touched.city ? "border-red-500" : ""
                  }
                />
                {errors.city && touched.city && (
                  <p className="text-xs text-red-600">{errors.city}</p>
                )}
              </div>
              {/* Zipcode */}
              <div className="space-y-2">
                <Label htmlFor="zipcode" required>
                  {i18n.t("zipcode")}
                </Label>
                <Input
                  id="zipcode"
                  aria-required="true"
                  name="zipcode"
                  value={values.zipcode}
                  onChange={handleChange}
                  onBlur={handleBlur}
                  className={
                    errors.zipcode && touched.zipcode ? "border-red-500" : ""
                  }
                />
                {errors.zipcode && touched.zipcode && (
                  <p className="text-xs text-red-600">{errors.zipcode}</p>
                )}
              </div>
            </div>
            {/* Currency */}
            <div className="space-y-2">
              <Label htmlFor="currency" required>
                {i18n.t("currency")}
              </Label>
              <Select
                value={values.currency?.value || ""}
                onValueChange={value => {
                  const selectedCurrency = currencyListOptions.find(
                    (c: any) => c.value === value
                  );
                  setFieldValue("currency", selectedCurrency || null);
                }}
              >
                <SelectTrigger
                  id="currency"
                  aria-required="true"
                  className={
                    errors.currency && touched.currency ? "border-red-500" : ""
                  }
                >
                  <SelectValue placeholder={i18n.t("clients.selectCurrency")} />
                </SelectTrigger>
                <SelectContent>
                  {currencyListOptions.map((currency: any) => (
                    <SelectItem key={currency.value} value={currency.value}>
                      {currency.label}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              {errors.currency && touched.currency && (
                <p className="text-xs text-red-600">{errors.currency}</p>
              )}
            </div>
            {/* Signature Toggle - only shown for edit mode and admin/owner users */}
            {formType === "edit" && isAdminUser && (
              <div className="flex items-center justify-between rounded-lg border p-4">
                <div className="space-y-0.5">
                  <Label htmlFor="signatureEnabled">
                    {i18n.t("clients.includeSignatureOnInvoices")}
                  </Label>
                  <p className="text-sm text-muted-foreground">
                    {i18n.t("clients.includeSignatureOnInvoicesDescription")}
                  </p>
                </div>
                <Switch
                  id="signatureEnabled"
                  checked={values.signatureEnabled}
                  onCheckedChange={checked =>
                    setFieldValue("signatureEnabled", checked)
                  }
                />
              </div>
            )}
            {/* Submit Button */}
            <div className="pt-4">
              <p className="mb-2 text-xs text-muted-foreground">
                * Required: Name, Address Line 1, Country, State, City, Zipcode,
                Currency
              </p>
              {missingRequiredFields.length > 0 && (
                <p className="mb-2 text-xs text-amber-600" aria-live="polite">
                  Missing required fields: {missingRequiredFields.join(", ")}
                </p>
              )}
              <Button
                type="submit"
                className="w-full"
                disabled={disableBtn(values, errors, submitting)}
              >
                {submitting
                  ? i18n.t("timeTracking.saving")
                  : formType === "edit"
                  ? i18n.t("save")
                  : i18n.t("clients.addNewClient")}
              </Button>
            </div>
          </Form>
        );
      }}
    </Formik>
  );
};

interface ClientEditorProps {
  client?: any;
  clientLogoUrl: string;
  handleDeleteLogo: any;
  setClientLogoUrl: any;
  setClientLogo: any;
  formType?: string;
  clientData?: any;
  setClientData?: any;
  setnewClient?: any;
  clientLogo?: any;
  setShowEditDialog?: any;
  submitting: boolean;
  setSubmitting: any;
  fetchDetails?: any;
}

export default ClientEditor;
