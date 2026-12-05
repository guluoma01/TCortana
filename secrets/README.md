# Secrets (placeholders only)

Put API keys in files next to this README on your machine. **Never commit real values.**

| File | Purpose |
|---|---|
| `DEEPSEEK_API_KEY` | DeepSeek chat API (reports / memory) |
| `ZHIPU_API_KEY` | Zhipu vision API (photo / body-management report) |

Suggested local setup:

```powershell
Copy-Item .\secrets\DEEPSEEK_API_KEY.example .\secrets\DEEPSEEK_API_KEY
Copy-Item .\secrets\ZHIPU_API_KEY.example .\secrets\ZHIPU_API_KEY
# then edit the new files and paste your keys (one line, no quotes)
```

The `.example` files are empty on purpose.
