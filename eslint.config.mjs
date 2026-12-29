/**
 * ESLint configuration for the admin control panel's source and its tests:
 * the recommended rules of ESLint, typescript-eslint, and React's hooks, the
 * panel's own formatting (checked by @stylistic, set to the style the panel is
 * written in), the plugin repositories' rules that keep the code on modern
 * JavaScript, and a check that the panel uses only features of the browsers it
 * supports. The built files in config/var/www/admin/control-panel/ are not read.
 */
import js from "@eslint/js";
import typescript from "@typescript-eslint/eslint-plugin";
import stylistic from "@stylistic/eslint-plugin";
import compat from "eslint-plugin-compat";
import reactHooks from "eslint-plugin-react-hooks";
import unicorn from "eslint-plugin-unicorn";
import globals from "globals";

/*
 * Unicorn rules that move code to modern built-ins and patterns: the same
 * list as the plugin repositories. Left off, as there: prefer-module, no-null,
 * prevent-abbreviations, filename-case, no-array-for-each, and
 * prefer-query-selector.
 */
const modernizationRules = Object.fromEntries(
  [
    "consistent-date-clone",
    "new-for-builtins",
    "no-array-push-push",
    "no-document-cookie",
    "no-for-loop",
    "no-instanceof-builtins",
    "no-negation-in-equality-check",
    "no-new-array",
    "no-typeof-undefined",
    "no-unnecessary-polyfills",
    "no-useless-spread",
    "prefer-add-event-listener",
    "prefer-array-find",
    "prefer-array-flat",
    "prefer-array-flat-map",
    "prefer-array-index-of",
    "prefer-array-some",
    "prefer-at",
    "prefer-blob-reading-methods",
    "prefer-date-now",
    "prefer-dom-node-append",
    "prefer-dom-node-dataset",
    "prefer-dom-node-remove",
    "prefer-dom-node-text-content",
    "prefer-event-target",
    "prefer-global-this",
    "prefer-includes",
    "prefer-keyboard-event-key",
    "prefer-logical-operator-over-ternary",
    "prefer-modern-dom-apis",
    "prefer-modern-math-apis",
    "prefer-negative-index",
    "prefer-node-protocol",
    "prefer-number-properties",
    "prefer-object-from-entries",
    "prefer-optional-catch-binding",
    "prefer-regexp-test",
    "prefer-set-has",
    "prefer-spread",
    "prefer-string-replace-all",
    "prefer-string-slice",
    "prefer-string-starts-ends-with",
    "prefer-structured-clone",
    "prefer-type-error",
    "text-encoding-identifier-case",
    "throw-new-error",
  ].map((rule) => [`unicorn/${rule}`, "error"]),
);

export default [
  {
    ignores: [".private/**", "config/**", "coverage/**", "node_modules/**", "vendor/**"],
  },
  js.configs.recommended,
  ...typescript.configs["flat/recommended"],
  // The panel's formatting: two-space indentation, double quotes, semicolons.
  stylistic.configs.customize({
    indent: 2,
    quotes: "double",
    semi: true,
    jsx: true,
    braceStyle: "1tbs",
    arrowParens: true,
    commaDangle: "only-multiline",
  }),
  {
    languageOptions: {
      sourceType: "module",
      globals: { ...globals.browser },
    },
    linterOptions: {
      reportUnusedDisableDirectives: "error",
      reportUnusedInlineConfigs: "error",
    },
    plugins: { unicorn },
    rules: {
      ...modernizationRules,
      // A sentence may hold a <code> element
      "@stylistic/jsx-one-expression-per-line": "off",
      // The plugin's versions differ on the "=" of a type with one option per line
      "@stylistic/operator-linebreak": ["error", "before", { overrides: { "=": "after" } }],
      "logical-assignment-operators": ["error", "always"],
      "no-useless-concat": "error",
      "no-var": "error",
      "object-shorthand": "error",
      "prefer-arrow-callback": "error",
      "prefer-const": "error",
      "prefer-exponentiation-operator": "error",
      "prefer-numeric-literals": "error",
      "prefer-object-has-own": "error",
      "prefer-object-spread": "error",
      "prefer-rest-params": "error",
      "prefer-spread": "error",
      "prefer-template": "error",
    },
  },
  {
    ...reactHooks.configs.flat.recommended,
    files: ["control-panel-src/src/**"],
  },
  {
    // The browsers come from the "browserslist" entry in package.json.
    ...compat.configs["flat/recommended"],
    files: ["control-panel-src/src/**"],
  },
  {
    files: ["control-panel-src/*.mts", "tests/js/**"],
    languageOptions: {
      globals: { ...globals.node },
    },
  },
];
