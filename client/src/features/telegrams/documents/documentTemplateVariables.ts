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

const SUPPORTED_DOCUMENT_TEMPLATE_VARIABLES = new Set([
  "organization",
  "date",
  "number",
  "subject",
]);

const DOCUMENT_TEMPLATE_TOKEN =
  /\{\{\s*(organization|date|number|subject)\s*\}\}/g;

const ANY_DOCUMENT_TEMPLATE_TOKEN = /\{\{\s*([^{}]+?)\s*\}\}/g;

export function renderDocumentTemplate(
  template: string,
  variables: DocumentTemplateVariables
): string {
  return template.replace(
    DOCUMENT_TEMPLATE_TOKEN,
    (_token, name: keyof DocumentTemplateVariables) => variables[name]
  );
}

/**
 * Returns unique, trimmed names for placeholders the renderer cannot fill.
 * The order follows the first appearance in the template.
 */
export function findUnknownDocumentTemplateVariables(
  template: string
): string[] {
  const unknown = new Set<string>();

  for (const match of template.matchAll(ANY_DOCUMENT_TEMPLATE_TOKEN)) {
    const name = match[1].trim();
    if (name && !SUPPORTED_DOCUMENT_TEMPLATE_VARIABLES.has(name)) {
      unknown.add(name);
    }
  }

  return [...unknown];
}
