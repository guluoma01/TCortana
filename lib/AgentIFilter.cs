using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using Microsoft.Win32;

namespace AgentExtract
{
    [ComImport, Guid("b824b49d-22ac-4161-ac8a-9916e8fa3f7f"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IInitializeWithStream
    {
        void Initialize(IStream pstream, uint grfMode);
    }

    [ComImport, Guid("b7d14566-0509-41cc-a909-a72a62555643"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IInitializeWithFile
    {
        void Initialize([MarshalAs(UnmanagedType.LPWStr)] string pszFilePath, uint grfMode);
    }

    [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile
    {
        void GetClassID(out Guid pClassID);
        [PreserveSig] int IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, uint dwMode);
        void Save(string pszFileName, bool fRemember);
        void SaveCompleted(string pszFileName);
        void GetCurFile(out IntPtr ppszFileName);
    }

    [ComImport, Guid("00000109-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistStream
    {
        void GetClassID(out Guid pClassID);
        [PreserveSig] int IsDirty();
        void Load(IStream pstm);
        void Save(IStream pstm, bool fClearDirty);
        void GetSizeMax(out long pcbSize);
    }

    [Flags]
    enum CHUNKSTATE : uint
    {
        CHUNK_TEXT = 0x1,
        CHUNK_VALUE = 0x2
    }

    enum CHUNK_BREAKTYPE : uint
    {
        CHUNK_NO_BREAK = 0,
        CHUNK_EOW = 1,
        CHUNK_EOS = 2,
        CHUNK_EOP = 3,
        CHUNK_EOC = 4
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PROPSPEC
    {
        public uint ulKind;
        public IntPtr data;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct FULLPROPSPEC
    {
        public Guid guidPropSet;
        public PROPSPEC psProperty;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct STAT_CHUNK
    {
        public uint idChunk;
        public CHUNK_BREAKTYPE breakType;
        public CHUNKSTATE flags;
        public uint locale;
        public FULLPROPSPEC attribute;
        public uint idChunkSource;
        public uint cwcStartSource;
        public uint cwcLenSource;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct FILTERREGION
    {
        public uint idChunk;
        public uint cwcStart;
        public uint cwcExtent;
    }

    [ComImport, Guid("89BCB740-6119-101A-BCB7-00DD010655AF"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFilter
    {
        [PreserveSig] int Init([MarshalAs(UnmanagedType.U4)] uint grfFlags, uint cAttributes, IntPtr aAttributes, ref uint pdwFlags);
        [PreserveSig] int GetChunk(out STAT_CHUNK pStat);
        [PreserveSig] int GetText(ref uint pcwcBuffer, IntPtr awcBuffer);
        [PreserveSig] int GetValue(ref IntPtr ppPropValue);
        [PreserveSig] int BindRegion(FILTERREGION origPos, ref Guid riid, out IntPtr ppunk);
    }

    public static class FilterText
    {
        [DllImport("query.dll", CharSet = CharSet.Unicode)]
        static extern int LoadIFilter(string pwcsPath, IntPtr pUnkOuter, out IntPtr ppIUnk);

        [DllImport("ole32.dll")]
        static extern int CoCreateInstance(ref Guid clsid, IntPtr pUnkOuter, uint dwClsContext, ref Guid iid, out IntPtr ppv);

        [DllImport("shlwapi.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
        static extern int SHCreateStreamOnFileEx(string pszFile, uint grfMode, uint dwAttributes, int fCreate, IntPtr pstmTemplate, out IStream ppstm);

        static readonly Guid IID_IUnknown = new Guid("00000000-0000-0000-C000-000000000046");
        static readonly Guid IID_IFilter = new Guid("89BCB740-6119-101A-BCB7-00DD010655AF");

        const int FILTER_E_END_OF_CHUNKS = unchecked((int)0x80041700);
        const int FILTER_E_NO_MORE_TEXT = unchecked((int)0x80041701);
        const int FILTER_E_NO_TEXT = unchecked((int)0x80041705);
        const int FILTER_S_LAST_TEXT = 0x00041709;

        public static string LastError;
        public static bool LastTruncated;

        public static string Extract(string path, int maxChars)
        {
            LastError = null;
            LastTruncated = false;
            IntPtr pUnk = IntPtr.Zero;
            IStream stream = null;
            try
            {
                if (string.IsNullOrEmpty(path) || !File.Exists(path))
                {
                    LastError = "File does not exist";
                    return null;
                }

                int hr = LoadIFilter(path, IntPtr.Zero, out pUnk);
                if (hr != 0 || pUnk == IntPtr.Zero)
                {
                    if (pUnk != IntPtr.Zero)
                    {
                        Marshal.Release(pUnk);
                        pUnk = IntPtr.Zero;
                    }

                    Guid clsid;
                    if (!TryResolve(path, out clsid))
                    {
                        LastError = "No system IFilter was found for this extension";
                        return null;
                    }

                    Guid iid = IID_IUnknown;
                    hr = CoCreateInstance(ref clsid, IntPtr.Zero, 1, ref iid, out pUnk);
                    if (hr != 0 || pUnk == IntPtr.Zero)
                    {
                        LastError = "Could not create IFilter, hr=0x" + ((uint)hr).ToString("X8");
                        return null;
                    }

                    object com = Marshal.GetObjectForIUnknown(pUnk);
                    hr = SHCreateStreamOnFileEx(path, 0x40, 0, 0, IntPtr.Zero, out stream);
                    bool loaded = false;
                    string bindErr = null;

                    try
                    {
                        IInitializeWithStream init = com as IInitializeWithStream;
                        if (init != null && stream != null)
                        {
                            init.Initialize(stream, 0);
                            loaded = true;
                        }
                    }
                    catch (Exception ex)
                    {
                        bindErr = ex.Message;
                    }

                    if (!loaded)
                    {
                        try
                        {
                            IPersistStream persist = com as IPersistStream;
                            if (persist != null && stream != null)
                            {
                                persist.Load(stream);
                                loaded = true;
                            }
                        }
                        catch (Exception ex)
                        {
                            bindErr = ex.Message;
                        }
                    }

                    if (!loaded)
                    {
                        try
                        {
                            IInitializeWithFile initFile = com as IInitializeWithFile;
                            if (initFile != null)
                            {
                                initFile.Initialize(path, 0);
                                loaded = true;
                            }
                        }
                        catch (Exception ex)
                        {
                            bindErr = ex.Message;
                        }
                    }

                    if (!loaded)
                    {
                        try
                        {
                            IPersistFile persistFile = com as IPersistFile;
                            if (persistFile != null)
                            {
                                persistFile.Load(path, 0);
                                loaded = true;
                            }
                        }
                        catch (Exception ex)
                        {
                            bindErr = ex.Message;
                        }
                    }

                    if (!loaded)
                    {
                        LastError = string.IsNullOrEmpty(bindErr)
                            ? "IFilter was created but could not load the file"
                            : ("IFilter could not load the file: " + bindErr);
                        return null;
                    }
                }

                IntPtr pFilt;
                Guid iidF = IID_IFilter;
                hr = Marshal.QueryInterface(pUnk, ref iidF, out pFilt);
                if (hr != 0)
                {
                    LastError = "Object does not support the IFilter interface";
                    return null;
                }

                IFilter filter = (IFilter)Marshal.GetTypedObjectForIUnknown(pFilt, typeof(IFilter));
                Marshal.Release(pFilt);

                uint pdw = 0;
                uint initFlags = 1 | 2 | 4 | 8 | 16 | 32;
                hr = filter.Init(initFlags, 0, IntPtr.Zero, ref pdw);
                if (hr != 0)
                {
                    LastError = "IFilter.Init failed, hr=0x" + ((uint)hr).ToString("X8");
                    return null;
                }

                StringBuilder sb = new StringBuilder();
                IntPtr buf = Marshal.AllocHGlobal(8192);
                try
                {
                    while (true)
                    {
                        STAT_CHUNK chunk;
                        hr = filter.GetChunk(out chunk);
                        if (hr == FILTER_E_END_OF_CHUNKS) break;
                        if (hr != 0) break;
                        if ((chunk.flags & CHUNKSTATE.CHUNK_TEXT) == 0) continue;

                        while (true)
                        {
                            uint cch = 2048;
                            hr = filter.GetText(ref cch, buf);
                            if (hr == FILTER_E_NO_MORE_TEXT || hr == FILTER_E_NO_TEXT) break;
                            if (cch > 0 && cch <= 2048 && (hr == 0 || hr == FILTER_S_LAST_TEXT))
                            {
                                sb.Append(Marshal.PtrToStringUni(buf, (int)cch));
                                if (maxChars > 0 && sb.Length >= maxChars)
                                {
                                    LastTruncated = true;
                                    return sb.ToString(0, maxChars);
                                }
                            }
                            if (hr == FILTER_S_LAST_TEXT || hr != 0) break;
                        }
                    }
                }
                finally
                {
                    Marshal.FreeHGlobal(buf);
                }

                return sb.ToString();
            }
            finally
            {
                if (stream != null)
                {
                    try { Marshal.ReleaseComObject(stream); } catch { }
                }
                if (pUnk != IntPtr.Zero)
                {
                    try { Marshal.Release(pUnk); } catch { }
                }
            }
        }

        static bool TryResolve(string path, out Guid clsid)
        {
            clsid = Guid.Empty;
            string ext = Path.GetExtension(path);
            if (string.IsNullOrEmpty(ext)) return false;
            try
            {
                using (RegistryKey extKey = Registry.ClassesRoot.OpenSubKey(ext + "\\PersistentHandler"))
                {
                    if (extKey == null) return false;
                    string ph = extKey.GetValue(null) as string;
                    if (string.IsNullOrEmpty(ph)) return false;
                    using (RegistryKey map = Registry.ClassesRoot.OpenSubKey("CLSID\\" + ph + "\\PersistentAddinsRegistered\\{89BCB740-6119-101A-BCB7-00DD010655AF}"))
                    {
                        if (map == null) return false;
                        string s = map.GetValue(null) as string;
                        if (string.IsNullOrEmpty(s)) return false;
                        clsid = new Guid(s);
                        return true;
                    }
                }
            }
            catch
            {
                return false;
            }
        }
    }
}