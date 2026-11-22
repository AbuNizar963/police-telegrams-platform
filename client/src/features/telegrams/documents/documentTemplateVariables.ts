/**
 * Replaces the supported document-template placeholders in plain text.
 *
 * The returned value is intentionally not HTML-escaped: callers must encode
 * it for the destination context (HTML text, attributes, or plain text).
 * Unknown placeholders are preserved so a template editor can surface them.
 */
export type DocumentTemplateVariables = {
  organization: string;
  date: string;
  number: string;
  subject: string;
};

const DOCUMENT_TEMPLATE_TOKEN =
  /\{\{\s*(organization|date|number|subject)\s*\}\}/g;

export function renderDocumentTemplate(
  template: string,
  variables: DocumentTemplateVariables
): string {
  return template.replace(
    DOCUMENT_TEMPLATE_TOKEN,
    (_token, name: keyof DocumentTemplateVariables) => variables[name]
  );
}
