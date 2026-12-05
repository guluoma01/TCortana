using System;
using System.IO;
using System.Text;
using System.Windows.Forms;
using System.Management.Automation;
using System.Management.Automation.Runspaces;

namespace CortanaLauncher
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            string root = AppDomain.CurrentDomain.BaseDirectory;
            if (string.IsNullOrEmpty(root))
            {
                root = Directory.GetCurrentDirectory();
            }
            root = Path.GetFullPath(root);
            string agent = Path.Combine(root, "agent.ps1");
            if (!File.Exists(agent))
            {
                MessageBox.Show("Could not find the entry script agent.ps1. Run Cortana from D:\\TCortana.", "Cortana", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }

            string command = "Panel";
            if (args != null && args.Length > 0 && string.Equals(args[0], "Wake", StringComparison.OrdinalIgnoreCase))
            {
                command = "Wake";
            }

            try
            {
                Directory.SetCurrentDirectory(root);
                using (Runspace rs = RunspaceFactory.CreateRunspace())
                {
                    rs.ApartmentState = System.Threading.ApartmentState.STA;
                    rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
                    rs.Open();
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    // Process-scope AllSigned: allow this tree's signed scripts, not a Bypass dropper.
                    ps.AddScript("Set-ExecutionPolicy -Scope Process -ExecutionPolicy AllSigned -Force");
                    ps.Invoke();
                    ps.Commands.Clear();

                    string escaped = agent.Replace("'", "''");
                    if (string.Equals(command, "Wake", StringComparison.OrdinalIgnoreCase))
                    {
                        ps.AddScript(
                            "$ErrorActionPreference = 'Continue'\n" +
                            "$script:CortanaLauncherOutput = & '" + escaped + "' -Command Wake *>&1 | Out-String\n");
                        ps.Invoke();
                        string text = GetPsText(ps, "CortanaLauncherOutput");
                        if (ps.HadErrors && string.IsNullOrWhiteSpace(text))
                        {
                            text = CollectErrors(ps);
                        }
                        if (string.IsNullOrWhiteSpace(text))
                        {
                            text = "Wake finished.";
                        }
                        MessageBoxButtons buttons = MessageBoxButtons.OK;
                        MessageBoxIcon icon = ps.HadErrors ? MessageBoxIcon.Warning : MessageBoxIcon.Information;
                        MessageBox.Show(text.Trim(), "Activate Cortana", buttons, icon);
                        return ps.HadErrors ? 1 : 0;
                    }

                    ps.AddScript("& '" + escaped + "' -Command Panel");
                    ps.Invoke();
                    if (ps.HadErrors)
                    {
                        string err = CollectErrors(ps);
                        if (string.IsNullOrWhiteSpace(err))
                        {
                            err = "Could not open the window.";
                        }
                        MessageBox.Show(err.Trim(), "Cortana", MessageBoxButtons.OK, MessageBoxIcon.Error);
                        return 1;
                    }
                    return 0;
                }
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show(ex.Message, "Cortana", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        private static string CollectErrors(PowerShell ps)
        {
            StringBuilder sb = new StringBuilder();
            if (ps == null || ps.Streams == null || ps.Streams.Error == null)
            {
                return string.Empty;
            }
            foreach (var err in ps.Streams.Error)
            {
                if (err != null)
                {
                    sb.AppendLine(err.ToString());
                }
            }
            return sb.ToString();
        }

        private static string GetPsText(PowerShell ps, string name)
        {
            try
            {
                object value = ps.Runspace.SessionStateProxy.GetVariable(name);
                if (value == null)
                {
                    return string.Empty;
                }
                return Convert.ToString(value) ?? string.Empty;
            }
            catch
            {
                return string.Empty;
            }
        }
    }
}
