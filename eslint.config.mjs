import tseslint from 'typescript-eslint';

export default tseslint.config(
  {
    ignores: ['cli/dist/**', 'node_modules/**'],
  },
  ...tseslint.configs.recommended
);
