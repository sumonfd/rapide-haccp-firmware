using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

// Decoupe un flux ESC/POS en etiquettes et en commandes entieres, et allege les
// images (lignes blanches sur 1 octet, marge droite retiree) : a 19200 bauds une
// etiquette passe de 26 s a une dizaine de secondes, au point pres.
public static class RapideTrame
{
    // Longueur de la commande qui commence en i (0 = inconnue).
    static int Longueur(byte[] f, int i)
    {
        int r = f.Length - i;
        byte a = f[i];
        if (a >= 0x20 || a == 0x0A || a == 0x0D || a == 0x09 || a == 0x0C || a == 0x00) return 1;
        if (r < 2) return 0;
        byte b = f[i + 1];
        if (a == 0x1B)
        {
            if (b == '@' || b == '2' || b == 'i' || b == 'm') return 2;
            if ("adJ3E!tRM-GV{ %=T".IndexOf((char)b) >= 0) return 3;
            if (b == '$' || b == '\\' || b == 'B') return 4;
            if (b == 'p') return 5;
            return 0;
        }
        if (a == 0x1D)
        {
            if ("!BaHhwfbrI/".IndexOf((char)b) >= 0) return 3;
            if (b == 'L' || b == 'W' || b == 'P' || b == '$' || b == '\\') return 4;
            if (b == 'V') { if (r < 3) return 0; return (f[i + 2] == 0 || f[i + 2] == 1 || f[i + 2] == 48 || f[i + 2] == 49) ? 3 : 4; }
            if (b == '(') { if (r < 5) return 0; return 5 + f[i + 3] + 256 * f[i + 4]; }
            if (b == 'v') { if (r < 8 || f[i + 2] != 0x30) return 0; return 8 + (f[i + 4] + 256 * f[i + 5]) * (f[i + 6] + 256 * f[i + 7]); }
            return 0;
        }
        if (a == 0x1C) { if (b == '.' || b == '&') return 2; if (b == '!' || b == 'C' || b == '-') return 3; return 0; }
        if (a == 0x10) { if (b == 0x04 || b == 0x05) return 3; return 0; }
        return 0;
    }

    static void Vider(List<byte[]> s, MemoryStream m) { if (m.Length > 0) { s.Add(m.ToArray()); m.SetLength(0); } }

    static byte[] Bande(byte[] f, int o, int larg, int y, int n, int w)
    {
        byte[] b = new byte[8 + w * n];
        b[0] = 0x1D; b[1] = 0x76; b[2] = 0x30; b[3] = 0;
        b[4] = (byte)(w & 255); b[5] = (byte)(w >> 8); b[6] = (byte)(n & 255); b[7] = (byte)(n >> 8);
        for (int k = 0; k < n; k++) Buffer.BlockCopy(f, o + (y + k) * larg, b, 8 + k * w, w);
        return b;
    }

    // Une image GS v 0 -> des bandes de octetsMax au plus, chacune a sa largeur utile.
    static void Image(List<byte[]> s, byte[] f, int i, int octetsMax, bool centre)
    {
        int larg = f[i + 4] + 256 * f[i + 5], haut = f[i + 6] + 256 * f[i + 7], o = i + 8;
        bool pleine = larg == 72 || larg == 48;                 // toute la largeur du papier
        bool alleger = !centre || pleine;
        if (centre && alleger) s.Add(new byte[] { 0x1B, 0x61, 0 });
        int[] utile = new int[haut];                            // largeur utile de chaque ligne (0 = blanche)
        for (int k = 0; k < haut; k++) { int l = larg; while (l > 0 && f[o + k * larg + l - 1] == 0) l--; utile[k] = l; }
        int lignesMax = Math.Max(1, Math.Min(4000, (octetsMax - 8) / larg));
        int y = 0;
        while (y < haut)
        {
            int fin = y; while (fin < haut && utile[fin] == 0) fin++;
            if (fin - y >= 6 || fin == haut)                    // un vrai blanc : 1 octet par ligne
            {
                for (int k = y; k < fin; k += 4000) s.Add(Bande(f, o, larg, k, Math.Min(4000, fin - k), alleger ? 1 : larg));
                y = fin; continue;
            }
            // Un bloc d'encre, jusqu'au prochain vrai blanc : jamais coupe au milieu d'une ligne de texte.
            int c = fin, blanc = 0, w = 1;
            while (c < haut && blanc < 6) { if (utile[c] == 0) blanc++; else { blanc = 0; w = Math.Max(w, utile[c]); } c++; }
            c -= blanc;
            if (!alleger) w = larg;
            for (int k = y; k < c; k += lignesMax) s.Add(Bande(f, o, larg, k, Math.Min(lignesMax, c - k), w));
            y = c;
        }
        if (centre && alleger) s.Add(new byte[] { 0x1B, 0x61, 1 });
    }

    // Les etiquettes du flux (une coupe = une fin d'etiquette) ; chacune est une suite
    // d'envois de octetsMax au plus, jamais coupes au milieu d'une commande.
    // partage : on n'envoie pas ESC @ (il effacerait les reglages de la caisse).
    public static List<List<byte[]>> Etiquettes(byte[] f, int octetsMax, bool partage)
    {
        List<List<byte[]>> tout = new List<List<byte[]>>();
        List<byte[]> cmd = new List<byte[]>();
        MemoryStream m = new MemoryStream();
        bool centre = false;
        int i = 0;
        while (i < f.Length)
        {
            int n = Longueur(f, i);
            if (n <= 0 || i + n > f.Length) { m.Write(f, i, f.Length - i); break; }   // inconnu : tel quel
            if (f[i] == 0x1B && f[i + 1] == '@')
            {
                centre = false;
                if (partage) { m.Write(new byte[] { 0x1B, 0x61, 0 }, 0, 3); i += n; continue; }
            }
            if (f[i] == 0x1B && f[i + 1] == 'a') centre = (f[i + 2] & 3) != 0;
            bool image = f[i] == 0x1D && f[i + 1] == 'v' && (f[i + 3] == 0 || f[i + 3] == 48) && n > 8;
            if (image) { Vider(cmd, m); Image(cmd, f, i, octetsMax, centre); }
            else m.Write(f, i, n);
            if (f[i] == 0x1D && f[i + 1] == 'V') { Vider(cmd, m); tout.Add(Grouper(cmd, octetsMax)); cmd = new List<byte[]>(); if (centre) m.Write(new byte[] { 0x1B, 0x61, 1 }, 0, 3); }
            i += n;
        }
        Vider(cmd, m);
        if (cmd.Count == 1 && cmd[0].Length == 3 && cmd[0][0] == 0x1B && cmd[0][1] == 0x61) cmd.Clear();      // alignement seul
        if (cmd.Count > 0) tout.Add(Grouper(cmd, octetsMax));
        return tout;
    }

    static List<byte[]> Grouper(List<byte[]> c, int octetsMax)
    {
        List<byte[]> s = new List<byte[]>();
        MemoryStream m = new MemoryStream();
        foreach (byte[] b in c)
        {
            if (m.Length > 0 && m.Length + b.Length > octetsMax) Vider(s, m);
            m.Write(b, 0, b.Length);
        }
        Vider(s, m);
        return s;
    }

    // L'envoi s'est arrete apres n octets : ce qu'il faut encore envoyer (en blanc) pour
    // finir la commande en cours, sinon l'imprimante avalerait le debut du ticket suivant.
    public static byte[] Fin(byte[] f, int n)
    {
        int i = 0;
        while (i < f.Length)
        {
            int l = Longueur(f, i);
            if (l <= 0 || i + l > f.Length) return new byte[0];
            if (i >= n) return new byte[0];
            if (n < i + l)
            {
                byte[] r = new byte[i + l - n];
                bool image = f[i] == 0x1D && f[i + 1] == 'v';
                for (int k = 0; k < r.Length; k++) r[k] = (image && n + k - i >= 8) ? (byte)0 : f[n + k];
                return r;
            }
            i += l;
        }
        return new byte[0];
    }
}

// Port serie de l'imprimante. Libre : on l'ouvre. Garde ouvert toute la journee par
// le logiciel de caisse (Windows refuse une 2e ouverture) : on imprime PAR la
// connexion que la caisse a deja ouverte (copie de sa poignee, rendue des la fin de
// l'envoi). Rien n'est installe, regle ni change chez elle ; on ne lit jamais ce
// qu'elle recoit ; on attend qu'elle ait fini son ticket.
public sealed class RapidePort
{
    [StructLayout(LayoutKind.Sequential)]
    struct DCB
    {
        public uint DCBlength; public uint BaudRate; public uint Drapeaux; public ushort wReserved;
        public ushort XonLim; public ushort XoffLim; public byte ByteSize; public byte Parity; public byte StopBits;
        public sbyte XonChar; public sbyte XoffChar; public sbyte ErrorChar; public sbyte EofChar; public sbyte EvtChar;
        public ushort wReserved1;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct COMMTIMEOUTS { public uint LectInter; public uint LectMul; public uint LectConst; public uint EcrMul; public uint EcrConst; }
    [StructLayout(LayoutKind.Sequential)]
    struct COMSTAT { public uint Drapeaux; public uint EnEntree; public uint EnSortie; }

    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int classe, IntPtr t, int lg, out int retour);
    [DllImport("ntdll.dll")] static extern int NtQueryObject(IntPtr h, int classe, IntPtr t, int lg, out int retour);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint acces, bool herite, int pid);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool DuplicateHandle(IntPtr de, IntPtr h, IntPtr vers, out IntPtr copie, uint acces, bool herite, uint options);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern int GetFileType(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern int QueryDosDevice(string nom, StringBuilder t, int max);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateFile(string nom, uint acces, uint partage, IntPtr sec, uint creation, uint attributs, IntPtr modele);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetCommState(IntPtr h, ref DCB d);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetCommState(IntPtr h, ref DCB d);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetCommTimeouts(IntPtr h, out COMMTIMEOUTS t);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetCommTimeouts(IntPtr h, ref COMMTIMEOUTS t);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool ClearCommError(IntPtr h, out uint err, out COMSTAT s);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool WriteFile(IntPtr h, IntPtr t, int n, out int ecrits, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool ReadFile(IntPtr h, IntPtr t, int n, out int lus, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool PurgeComm(IntPtr h, uint quoi);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetOverlappedResult(IntPtr h, IntPtr ov, out int n, bool attendre);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CancelIoEx(IntPtr h, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool DeviceIoControl(IntPtr h, uint code, IntPtr e, int le, IntPtr s, int ls, out int lu, IntPtr ov);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateEvent(IntPtr sec, bool manuel, bool etat, string nom);
    [DllImport("kernel32.dll")] static extern int WaitForSingleObject(IntPtr h, int ms);
    [DllImport("kernel32.dll")] static extern int GetCurrentThreadId();
    [DllImport("kernel32.dll")] static extern IntPtr OpenThread(uint acces, bool herite, int id);
    [DllImport("kernel32.dll")] static extern bool CancelSynchronousIo(IntPtr fil);

    static readonly IntPtr Rien = new IntPtr(-1);

    // Programmes de Windows qu'on n'ouvre jamais.
    static readonly HashSet<string> Exclus = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "Idle", "System", "Registry", "Secure System", "Memory Compression", "smss", "csrss", "wininit", "winlogon",
        "services", "lsass", "LsaIso", "svchost", "MsMpEng", "NisSrv", "MpDefenderCoreService", "SecurityHealthService", "DefenderAiPlatformHost", "DefenderSessionHelper", "SgrmBroker",
        "fontdrvhost", "dwm", "vmms", "vmcompute", "audiodg", "WmiPrvSE", "conhost", "dllhost", "sihost", "ctfmon" };
    static readonly Dictionary<string, long[]> Connues = new Dictionary<string, long[]>();   // port -> programme, poignee
    static readonly HashSet<string> Bloquantes = new HashSet<string>();                    // poignees qui n'ont pas repondu a temps
    static readonly Dictionary<string, string> Tardives = new Dictionary<string, string>();   // ... et leur reponse, si elle arrive ensuite
    static readonly Dictionary<string, RapidePort> Retenus = new Dictionary<string, RapidePort>();   // port -> etiquette qui attend l'imprimante
    static readonly Queue<Envoi> Attendues = new Queue<Envoi>();                                     // comment elles ont fini
    static readonly Dictionary<string, DCB> Reglages = new Dictionary<string, DCB>();                // port -> reglages choisis par la caisse
    static readonly HashSet<string> Comptent = new HashSet<string>();                                // ports dont le pilote compte vraiment les octets
    static readonly Dictionary<string, int> Questions = new Dictionary<string, int>();               // port -> indices que la caisse questionne l'imprimante sans arret (3 = oui)

    // ---- resultat d'un envoi ----
    // Statut : ok | libre (la caisse ne le garde plus) | introuvable | refuse (droits) | occupe (la caisse
    //          imprime sans arret) | attente (l'imprimante demande d'attendre) | bloque | autre (pas une
    //          imprimante) | erreur
    // Etat : papier | capot, quand l'imprimante le dit elle-meme (rien n'a ete envoye).
    // Promis : l'etiquette commencee reste en file et sortira des que l'imprimante sera prete
    //          (Faites la compte deja).
    public sealed class Envoi
    {
        public string Statut = "erreur", Raison = "", Programme = "", Refuses = "", Port = "", Etat = "";
        public bool Partage, Promis, Compteur; public int Pid, Bauds, Bits, Parite, DelaiMs;
        public int Etiquettes, Faites, Octets; public byte[] Reste = new byte[0];
        public long MsRecherche, MsTotal;
    }

    readonly string port; readonly byte[] flux; readonly int bauds; readonly bool seulementVoir; bool finImage;
    readonly Envoi r = new Envoi();
    IntPtr h = IntPtr.Zero;
    long echeance, finAttente = 600000, evenements = -1, signalDtr = -1, mouvement; volatile int fil; bool vuBouger; volatile bool detache, enEcriture; int delaiParOctet, codeEcriture; bool sansCompteur, exact = true;
    readonly Stopwatch montre = Stopwatch.StartNew();
    readonly ManualResetEvent fini = new ManualResetEvent(false);

    RapidePort(string p, byte[] f, int b, bool voir) { port = p.ToUpperInvariant(); r.Port = port; flux = f; bauds = b; seulementVoir = voir; }

    void Etape(int ms) { Interlocked.Exchange(ref echeance, montre.ElapsedMilliseconds + ms); }

    // Tout se passe dans un fil a part : si un appel reste bloque (poignee
    // "synchrone" deja prise par la caisse), on l'arrete et on rend la main.
    Envoi Lancer(ThreadStart travail)
    {
        // Une etiquette attend deja cette imprimante (papier fini...) : on passe apres elle.
        RapidePort avant = null;
        if (!seulementVoir) lock (Retenus) Retenus.TryGetValue(port, out avant);
        if (avant != null && !avant.fini.WaitOne(finImage ? 0 : 20000))
        {
            r.Statut = "attente"; r.Raison = "une etiquette attend deja l'imprimante"; r.Partage = true; r.Programme = avant.r.Programme;
            r.MsTotal = montre.ElapsedMilliseconds;
            return r;
        }
        Etape(30000);
        Thread t = new Thread(delegate()
        {
            fil = GetCurrentThreadId();
            try { travail(); } catch (Exception x) { r.Statut = "erreur"; r.Raison = x.Message; }
            finally
            {
                fil = 0; IntPtr x = h; h = IntPtr.Zero; if (x != IntPtr.Zero) CloseHandle(x);
                if (detache) lock (Retenus) { Retenus.Remove(port); Attendues.Enqueue(r); }
                fini.Set();
            }
        });
        t.IsBackground = true; t.Start();
        int arrets = 0;
        while (!fini.WaitOne(40))
        {
            if (detache)
            {
                Envoi e = new Envoi(); e.Port = port; e.Statut = "attente"; e.Raison = "l'imprimante demande d'attendre"; e.Promis = true; e.Partage = true; e.Programme = r.Programme;
                e.Pid = r.Pid; e.Bauds = r.Bauds; e.Bits = r.Bits; e.Etiquettes = r.Etiquettes; e.Faites = r.Etiquettes; e.Octets = r.Octets; e.MsTotal = montre.ElapsedMilliseconds;
                return e;
            }
            if (montre.ElapsedMilliseconds < Interlocked.Read(ref echeance) + 1500) continue;
            if (enEcriture && arrets == 0 && Patienter(true)) continue;     // poignee "synchrone" : meme attente, plus courte
            Debloquer();
            if (++arrets > 60)
            {
                Envoi e = new Envoi(); e.Statut = "bloque"; e.Raison = "aucune reponse de " + port; e.Programme = r.Programme;
                e.Partage = r.Partage; e.Bauds = r.Bauds; e.Etiquettes = r.Etiquettes; e.Faites = r.Faites; e.MsTotal = montre.ElapsedMilliseconds;
                return e;
            }
        }
        r.MsTotal = montre.ElapsedMilliseconds;
        return r;
    }

    // Qui garde ce port ? (rien n'est imprime)
    public static Envoi Voir(string port) { RapidePort p = new RapidePort(port, new byte[0], 0, true); return p.Lancer(p.ParLaCaisse); }
    // Imprime par la connexion deja ouverte par la caisse.
    public static Envoi Partager(string port, byte[] flux) { RapidePort p = new RapidePort(port, flux, 0, false); return p.Lancer(p.ParLaCaisse); }
    // Imprime sur un port libre (Statut "occupe" + Raison "5" : garde par un programme).
    public static Envoi Direct(string port, int bauds, byte[] flux) { RapidePort p = new RapidePort(port, flux, bauds, false); return p.Lancer(p.PortLibre); }

    // Termine une image restee au milieu (octets blancs), si l'imprimante est prete tout de suite.
    public static Envoi Finir(string port, int bauds, byte[] reste)
    {
        RapidePort p = new RapidePort(port, reste, bauds, false); p.finImage = true;
        return p.Lancer(delegate() { p.PortLibre(); if (p.r.Statut == "garde") p.ParLaCaisse(); });
    }

    // Comment a fini une etiquette qui attendait l'imprimante (null = rien de nouveau).
    public static Envoi Attendue() { lock (Retenus) return Attendues.Count > 0 ? Attendues.Dequeue() : null; }

    public static string NomNt(string port)
    {
        StringBuilder s = new StringBuilder(2048);
        return QueryDosDevice(port, s, 2000) > 0 ? s.ToString() : "";
    }

    void PortLibre()
    {
        h = CreateFile("\\\\.\\" + port, 0xC0000000, 0, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
        if (h == Rien)
        {
            int e = Marshal.GetLastWin32Error(); h = IntPtr.Zero;
            r.Statut = e == 5 ? "garde" : "erreur"; r.Raison = e == 2 ? port + " n'existe pas" : "code Windows " + e;
            return;
        }
        DCB d = new DCB(); d.DCBlength = (uint)Marshal.SizeOf(typeof(DCB));
        GetCommState(h, ref d);
        d.BaudRate = (uint)bauds; d.ByteSize = 8; d.Parity = 0; d.StopBits = 0; d.Drapeaux = 0x1011;    // 8N1, DTR et RTS actifs, sans controle de flux
        DCB caisse; if (finImage) lock (Connues) if (Reglages.TryGetValue(port, out caisse)) d = caisse;
        if (!SetCommState(h, ref d))
        {
            int e = Marshal.GetLastWin32Error();
            r.Statut = "erreur"; r.Raison = e == 1 ? port + " est pris par une imprimante Windows reglee sur ce port" : "vitesse " + bauds + " refusee (code Windows " + e + ")";
            return;
        }
        COMMTIMEOUTS c = new COMMTIMEOUTS(); c.LectInter = 0xFFFFFFFF;
        SetCommTimeouts(h, ref c);
        r.Bauds = bauds; r.Bits = 8;
        if (!finImage && !Prete()) { r.Statut = "attente"; return; }
        Imprimer(0);
        if (finImage && r.Octets == 0) return;                  // pas prete : le port est rendu tout de suite (la caisse redemarre peut-etre)
        // Laisse partir les derniers octets avant de fermer (DTR retombe a la fermeture).
        for (int i = 0; i < 40; i++) { bool b; Etape(2000); if (EnAttente(out b) <= 0) break; Thread.Sleep(50); }
        Thread.Sleep(300);
    }

    // Port a nous : l'imprimante dit elle-meme s'il lui manque du papier (DLE EOT 4) ou si le
    // capot est ouvert (DLE EOT 2). Pas de reponse : on envoie comme avant.
    bool Prete()
    {
        for (int n = 4; n >= 2; n -= 2)
        {
            PurgeComm(h, 8);                                    // ce qu'elle a dit avant ne compte pas
            if (Ecrire(new byte[] { 0x10, 0x04, (byte)n }, 1500) < 3) { codeEcriture = 0; return true; }
            int b = LireUn(500);
            if (b < 0 || (b & 0x93) != 0x12) return true;
            if (n == 4 && (b & 0x60) == 0x60) { r.Etat = "papier"; r.Raison = "plus de papier"; return false; }
            if (n == 2 && (b & 0x04) != 0) { r.Etat = "capot"; r.Raison = "capot ouvert"; return false; }
        }
        return true;
    }

    // Un octet recu, -1 si rien n'arrive.
    int LireUn(int maxMs)
    {
        Stopwatch t = Stopwatch.StartNew();
        while (t.ElapsedMilliseconds < maxMs)
        {
            uint err; COMSTAT s; Etape(3000);
            if (ClearCommError(h, out err, out s) && s.EnEntree > 0) break;
            Thread.Sleep(10);
        }
        if (t.ElapsedMilliseconds >= maxMs) return -1;
        IntPtr b = Marshal.AllocHGlobal(8), ov = Marshal.AllocHGlobal(64), ev = CreateEvent(IntPtr.Zero, true, false, null);
        try
        {
            for (int i = 0; i < 64; i += 8) Marshal.WriteInt64(ov, i, 0);
            Marshal.WriteIntPtr(ov, 2 * IntPtr.Size + 8, ev);
            int n; bool ok = ReadFile(h, b, 1, out n, ov);
            if (!ok && Marshal.GetLastWin32Error() == 997) { if (WaitForSingleObject(ev, 500) != 0) CancelIoEx(h, ov); ok = GetOverlappedResult(h, ov, out n, true); }
            return ok && n == 1 ? Marshal.ReadByte(b) : -1;
        }
        finally { CloseHandle(ev); Marshal.FreeHGlobal(ov); Marshal.FreeHGlobal(b); }
    }

    void ParLaCaisse()
    {
        r.Partage = true;
        if (!Trouver()) return;
        Etape(3000);
        DCB d = new DCB(); d.DCBlength = (uint)Marshal.SizeOf(typeof(DCB));
        if (!GetCommState(h, ref d)) { r.Statut = "bloque"; r.Raison = "le port ne repond pas (code Windows " + Marshal.GetLastWin32Error() + ")"; return; }
        r.Bauds = (int)d.BaudRate; r.Bits = d.ByteSize; r.Parite = d.Parity;
        COMMTIMEOUTS c;
        if (GetCommTimeouts(h, out c)) { r.DelaiMs = (int)Math.Min(c.EcrConst, 3600000u); delaiParOctet = (int)Math.Min(c.EcrMul, 1000u); }
        if (r.Bits != 8) { r.Statut = "autre"; r.Raison = r.Bits + " bits : balance ou terminal de paiement, pas une imprimante a tickets"; return; }
        if (seulementVoir) { r.Statut = "ok"; return; }
        lock (Connues) Reglages[port] = d;
        signalDtr = Question(0x001B0078, 4, 0); evenements = Question(0x001B0040, 4, 0);
        Imprimer(800);
    }

    // Envoie les etiquettes une par une. calmeMs : silence de la caisse exige avant chacune.
    void Imprimer(int calmeMs)
    {
        double msOctet = 10000.0 / Math.Max(300, r.Bauds);
        if (finImage)
        {
            if (!AttendrePrete(r.Partage ? 200 : 0)) { r.Statut = "attente"; return; }
            byte[] bout = new byte[Math.Min(48, flux.Length)], suite = new byte[flux.Length - bout.Length];
            Buffer.BlockCopy(flux, 0, bout, 0, bout.Length); Buffer.BlockCopy(flux, bout.Length, suite, 0, suite.Length);
            r.Octets = Ecrire(bout, 400 + (int)(bout.Length * msOctet));
            if (r.Octets == bout.Length && suite.Length > 0) r.Octets += Ecrire(suite, (int)(suite.Length * msOctet * 1.5) + 3000);
            r.Statut = r.Octets == flux.Length ? "ok" : r.Octets == 0 ? "attente" : "bloque";
            return;
        }
        // Une etiquette part d'un seul tenant (rien ne peut se glisser au milieu), 18 s au plus,
        // et sans depasser le delai d'ecriture que la caisse a regle sur ce port.
        double max = 18000.0 / msOctet;
        double parOctet = msOctet - 0.7 * delaiParOctet;
        if ((r.DelaiMs > 0 || delaiParOctet > 0) && parOctet > 0) max = Math.Min(max, 0.7 * r.DelaiMs / parOctet);
        List<List<byte[]>> tout = RapideTrame.Etiquettes(flux, (int)Math.Max(600, Math.Min(max, 1000000)), r.Partage);
        r.Etiquettes = tout.Count;
        bool calme = false, questionne = false;
        if (calmeMs > 0)
        {
            if (!AttendreCalme(calmeMs, 45000)) { r.Statut = "occupe"; r.Raison = "la caisse imprime sans arret"; return; }
            calme = true;
            // Cette caisse questionne l'imprimante sans arret (papier ? capot ?) : elle attendrait la
            // reponse pendant toute l'etiquette. Des envois de 2 s au plus lui laissent la parole.
            int q; lock (Connues) Questions.TryGetValue(port, out q);
            questionne = q >= 3;
            if (questionne) tout = RapideTrame.Etiquettes(flux, (int)Math.Max(600, Math.Min(max, 2000.0 / msOctet)), r.Partage);
        }
        foreach (List<byte[]> etiquette in tout)
        {
            if (calmeMs > 0 && !calme && !AttendreCalme(calmeMs, 45000)) { r.Statut = "occupe"; r.Raison = "la caisse imprime sans arret"; return; }
            calme = false; bool reprise = false;
            if (!AttendrePrete(5000)) { r.Statut = "attente"; r.Raison = "l'imprimante n'est pas prete"; return; }
            if (r.Partage && !CaisseLa()) { r.Statut = r.Faites == 0 ? "libre" : "erreur"; r.Raison = "la caisse vient de fermer le port"; return; }
            for (int k = 0; k < etiquette.Count; k++)
            {
                byte[] b = etiquette[k];
                if (k > 0 && r.Partage && !CaisseLa()) { r.Statut = "erreur"; r.Raison = "la caisse vient de fermer le port"; return; }
                long avant = Partis();
                int n = Ecrire(b, (int)(b.Length * msOctet * 1.5) + 8000);
                r.Octets += n;
                if (questionne && k + 1 < etiquette.Count) Thread.Sleep(30);         // son tour de parler : Windows ne le lui garde pas
                // Etiquette en plusieurs envois : la caisse a commence un ticket entre-temps ?
                // On la laisse le finir, il reste entier ; puis l'etiquette, coupee en deux, est
                // recommencee du debut (une seule fois).
                if (n == b.Length && calmeMs > 0 && k + 1 < etiquette.Count && CaisseEcrit(avant, n))
                {
                    if (!AttendreCalme(calmeMs, 45000)) { r.Statut = "occupe"; r.Raison = "la caisse imprime sans arret"; return; }
                    if (!reprise) { reprise = true; k = -1; continue; }
                }
                if (n < b.Length)
                {
                    r.Reste = detache && exact ? Suite(etiquette, k, n) : RapideTrame.Fin(b, n);
                    if (r.Reste.Length > 0 && !exact) { byte[] x = new byte[r.Reste.Length + 2048]; r.Reste.CopyTo(x, 0); r.Reste = x; }
                    r.Statut = codeEcriture == 258 || codeEcriture == 995 ? "bloque" : "erreur";
                    r.Raison = n + " octets sur " + b.Length + " (code Windows " + codeEcriture + ")";
                    return;
                }
            }
            r.Faites++;
        }
        r.Statut = "ok";
    }

    // Ce qui reste d'une etiquette, arretee dans son envoi k apres n octets.
    static byte[] Suite(List<byte[]> e, int k, int n)
    {
        MemoryStream m = new MemoryStream(); m.Write(e[k], n, e[k].Length - n);
        for (int i = k + 1; i < e.Count; i++) m.Write(e[i], 0, e[i].Length);
        return m.ToArray();
    }

    // Octets que Windows n'a pas encore envoyes (-1 = inconnu). retenu : l'imprimante
    // demande d'attendre (papier, capot, eteinte), si la caisse a regle ce controle.
    int EnAttente(out bool retenu)
    {
        uint err; COMSTAT s; retenu = false;
        if (!ClearCommError(h, out err, out s)) return -1;
        retenu = (s.Drapeaux & 0xF) != 0;
        return (int)s.EnSortie;
    }

    // Octets partis sur ce port, tous programmes confondus (compteur du pilote). -1 : pas compte.
    long Partis()
    {
        if (sansCompteur) return -1;
        long n = Question(0x001B008C, 24, 4);
        if (n < 0) sansCompteur = true; else r.Compteur = true;
        return n;
    }

    // Une question au pilote du port, sans aucun effet sur lui. -1 : pas de reponse.
    long Question(uint code, int taille, int ou)
    {
        IntPtr t = Marshal.AllocHGlobal(32), ov = Marshal.AllocHGlobal(64), ev = CreateEvent(IntPtr.Zero, true, false, null);
        try
        {
            for (int i = 0; i < 64; i += 8) Marshal.WriteInt64(ov, i, 0);
            Marshal.WriteIntPtr(ov, 2 * IntPtr.Size + 8, new IntPtr(ev.ToInt64() | 1));
            int lu; Etape(3000);
            bool ok = DeviceIoControl(h, code, IntPtr.Zero, 0, t, taille, out lu, ov);
            if (!ok && Marshal.GetLastWin32Error() == 997) { if (WaitForSingleObject(ev, 1000) != 0) CancelIoEx(h, ov); ok = GetOverlappedResult(h, ov, out lu, true); }
            if (!ok || lu < ou + 4) return -1;
            return (uint)Marshal.ReadInt32(t, ou);
        }
        finally { CloseHandle(ev); Marshal.FreeHGlobal(ov); Marshal.FreeHGlobal(t); }
    }

    // La caisse est-elle en train de fermer son port ? Beaucoup de logiciels (.NET) attendent alors
    // la fin de tout ce qui est en file, donc aussi de NOTRE etiquette : sans papier, la caisse
    // resterait figee. Elle baisse le signal DTR et coupe ses evenements : on le voit.
    // Port deja ferme, ou caisse arretee de force : notre copie est la derniere, a rendre aussi.
    bool CaisseFerme()
    {
        if (!r.Partage) return false;
        if (!CaisseLa()) return true;
        return (signalDtr > 0 && (signalDtr & 1) == 1 && (Question(0x001B0078, 4, 0) & 1) == 0) || (evenements > 0 && Question(0x001B0040, 4, 0) == 0);
    }

    // Au-dela, c'est un ticket ; en dessous, une question d'etat (DLE EOT = 3 octets).
    const int Petit = 8;
    void Indice(int n) { lock (Connues) { int v; Questions.TryGetValue(port, out v); Questions[port] = Math.Max(0, Math.Min(6, v + n)); } }

    // Apres un de nos envois de n octets : la caisse a-t-elle commence un ticket ?
    bool CaisseEcrit(long avant, int n)
    {
        for (int i = 0; ; i++)
        {
            bool b; Etape(3000);
            int q = EnAttente(out b); long p = Partis();
            if (q > Petit) return true;
            if (avant >= 0 && p >= 0)
            {
                long plus = (long)unchecked((uint)p - (uint)avant) - n;
                if (plus > Petit) return true;
                if (plus <= 0 && q <= 0) return false;
                if (i >= 4) { Indice(1); return false; }                                 // quelques octets, puis rien pendant 60 ms
            }
            else if (i >= 3) return false;              // ce pilote ne compte pas : on regarde 45 ms
            Thread.Sleep(15);
        }
    }

    // La caisse tient-elle toujours ce port ? Si elle vient de le fermer (ou s'est arretee),
    // notre copie l'empecherait de le rouvrir : on la rend tout de suite.
    bool CaisseLa()
    {
        IntPtr x = h, t = Marshal.AllocHGlobal(64);
        try { int lu; if (x != IntPtr.Zero && NtQueryObject(x, 0, t, 56, out lu) == 0) return Marshal.ReadInt32(t, 8) > 1; }      // nombre de copies ouvertes, la notre comprise
        finally { Marshal.FreeHGlobal(t); }
        IntPtr p = OpenProcess(0x00100000, false, r.Pid);
        if (p == IntPtr.Zero) return Marshal.GetLastWin32Error() != 87;
        bool la = WaitForSingleObject(p, 0) != 0; CloseHandle(p); return la;
    }

    // Papier fini, capot ouvert : l'imprimante ne prend plus rien. L'etiquette commencee
    // reste en file, comme un ticket de la caisse : elle sort toute seule des que
    // l'imprimante est prete, et les tickets suivants restent entiers. 10 min au plus (2 min
    // quand la caisse pourrait attendre avec nous : poignee "synchrone", ou pilote qui ne compte
    // pas les octets), et le port est rendu tout de suite si la caisse se ferme. (Arreter l'envoi au milieu d'une image ferait avaler le ticket
    // suivant par l'imprimante : la suite est renvoyee des que possible, voir Finir.)
    bool Patienter(bool synchrone)
    {
        if (!r.Partage || finImage || montre.ElapsedMilliseconds > finAttente || !CaisseLa()) return false;
        if (detache) return true;
        bool sur; lock (Connues) sur = Comptent.Contains(port);
        if (synchrone || !sur) finAttente = montre.ElapsedMilliseconds + (synchrone ? 90000 : 120000);
        lock (Retenus) Retenus[port] = this;
        detache = true;
        Thread s = new Thread(delegate() { while (!fini.WaitOne(250)) if (montre.ElapsedMilliseconds > finAttente || !CaisseLa()) Debloquer(); });
        s.IsBackground = true; s.Start();
        return true;
    }

    // Arrete un appel reste bloque dans Windows.
    void Debloquer()
    {
        int id = fil; if (id == 0) return;
        IntPtr x = OpenThread(1, false, id);
        if (x != IntPtr.Zero) { CancelSynchronousIo(x); CloseHandle(x); }
    }

    // Attend que la caisse n'imprime plus depuis calmeMs. Une question d'etat (quelques octets,
    // puis un silence) n'est pas un ticket : certaines caisses en posent plusieurs par seconde.
    bool AttendreCalme(int calmeMs, int maxMs)
    {
        Stopwatch total = Stopwatch.StartNew(), calme = Stopwatch.StartNew(), rafale = Stopwatch.StartNew(), retenue = Stopwatch.StartNew(), appel = new Stopwatch();
        long avant = Partis(), octets = 0; int questions = 0, lents = 0; bool rend = false;
        while (!rend && total.ElapsedMilliseconds < maxMs)
        {
            Etape(3000);
            if (r.Partage && !CaisseLa()) return true;              // elle a ferme son port : plus rien a attendre
            appel.Reset(); appel.Start();
            bool retenu; int q = EnAttente(out retenu); long p = Partis(), duree = appel.ElapsedMilliseconds;
            if (q > Petit) { calme.Restart(); rafale.Restart(); octets = Petit + 1; avant = p; }                  // un ticket
            else if (q > 0 || p != avant)
            {
                if (rafale.ElapsedMilliseconds >= 90) octets = 0;                                                  // une nouvelle rafale
                octets += p >= 0 && avant >= 0 ? (long)unchecked((uint)p - (uint)avant) : Math.Max(0, q);
                avant = p; rafale.Restart();
                if (octets > Petit) calme.Restart();
            }
            else
            {
                if (octets > 0 && octets <= Petit && rafale.ElapsedMilliseconds >= 90) { octets = 0; questions++; }
                if (duree >= 15) lents++;                           // poignee "synchrone" : nos appels attendent la fin des siens
            }
            if (!retenu) retenue.Restart();
            else if (retenue.ElapsedMilliseconds >= 5000) return true;          // papier fini, son ticket attend : AttendrePrete le dira
            rend = calme.ElapsedMilliseconds >= calmeMs && rafale.ElapsedMilliseconds >= 90;
            if (!rend) Thread.Sleep(15);
        }
        Indice(questions >= 2 || lents >= 3 ? 3 : questions == 1 ? 1 : -1);
        return rend;
    }

    bool AttendrePrete(int maxMs)
    {
        Stopwatch t = Stopwatch.StartNew();
        while (true)
        {
            bool b; Etape(3000); EnAttente(out b);
            if (!b) return true;
            if (t.ElapsedMilliseconds >= maxMs) return false;
            Thread.Sleep(100);
        }
    }

    // Ecrit tout le bloc ; rend le nombre d'octets partis. Si la caisse a regle un delai
    // court, Windows rend la main avant la fin : on continue tout de suite.
    int Ecrire(byte[] b, int maxMs)
    {
        int fait = 0; long limite = maxMs;
        Stopwatch t = Stopwatch.StartNew(); mouvement = montre.ElapsedMilliseconds; vuBouger = false;
        while (fait < b.Length)
        {
            long a = t.ElapsedMilliseconds;
            if (a >= limite) { if (CaisseFerme() || !Patienter(false)) { codeEcriture = 258; break; } limite = a + maxMs; }
            int n = EcrireUneFois(b, fait, b.Length - fait, (int)(limite - a));
            fait += n;
            if (codeEcriture != 0) break;
            if (n > 0) { mouvement = montre.ElapsedMilliseconds; vuBouger = true; limite = Math.Max(limite, t.ElapsedMilliseconds + 3000); continue; }
            if (t.ElapsedMilliseconds - a < 200) Thread.Sleep(50);              // rendu tout de suite : on ne tourne pas a vide
            if (montre.ElapsedMilliseconds - mouvement < 8000) continue;
            if (CaisseFerme() || !Patienter(false)) { codeEcriture = 258; break; }
            limite = t.ElapsedMilliseconds + maxMs;
        }
        return fait;
    }

    int EcrireUneFois(byte[] b, int de, int n, int maxMs)
    {
        GCHandle g = GCHandle.Alloc(b, GCHandleType.Pinned);
        IntPtr ev = CreateEvent(IntPtr.Zero, true, false, null), ov = Marshal.AllocHGlobal(64);
        try
        {
            for (int i = 0; i < 64; i += 8) Marshal.WriteInt64(ov, i, 0);
            // Bit 0 a 1 : la fin de NOTRE envoi n'est jamais annoncee au logiciel de
            // caisse (sinon il recevrait un evenement qu'il n'attend pas).
            Marshal.WriteIntPtr(ov, 2 * IntPtr.Size + 8, new IntPtr(ev.ToInt64() | 1));
            int w; bool arrete = false, tranche = false, sur;
            long depart = Partis(); lock (Connues) { if (depart > 0) Comptent.Add(port); sur = Comptent.Contains(port); }
            Etape(maxMs); enEcriture = true;
            bool ok = WriteFile(h, new IntPtr(g.AddrOfPinnedObject().ToInt64() + de), n, out w, ov);
            int e = ok ? 0 : Marshal.GetLastWin32Error();
            if (!ok && e == 997)
            {
                Stopwatch t = Stopwatch.StartNew();
                long limite = maxMs, compte = -9; int file = -9, derriere = 0;
                while (WaitForSingleObject(ev, file == -9 ? 60 : 250) != 0)
                {
                    bool retenu; Etape(3000);
                    int q = EnAttente(out retenu); long c = Partis(), a = t.ElapsedMilliseconds, m = montre.ElapsedMilliseconds;
                    if (compte >= 0 && c > compte) { sur = true; lock (Connues) Comptent.Add(port); }
                    if (c != compte || q != file) { if (file != -9) { mouvement = m; vuBouger = true; limite = Math.Max(limite, a + 3000); } compte = c; file = q; }     // ca avance
                    long calme = m - mouvement;
                    // Quelques octets de la caisse attendent derriere nous : une question a l'imprimante (envois plus courts ensuite).
                    int d = r.Partage && depart >= 0 && c >= 0 ? q - (n - (int)(c - depart)) : 0;
                    if (d >= 3 && d <= Petit && d == derriere) Indice(3);
                    derriere = d;
                    if (calme >= 1000 && CaisseFerme()) { arrete = true; CancelIoEx(h, ov); break; }      // elle ferme, ou s'est arretee : on lui laisse la place
                    // Plus rien ne part : l'etiquette est retiree de la file et remise aussitot, toutes les
                    // 1,5 s. Une caisse qui ferme son port attend que la file soit vide : elle resterait
                    // figee. Jamais si un ticket de la caisse attend derriere (il passerait devant).
                    if (calme >= 1000 && a >= 1500 && r.Partage && !finImage && sur && depart >= 0 && c >= 0 && q == n - (int)(c - depart)) { tranche = true; CancelIoEx(h, ov); break; }
                    bool fige = calme >= 8000;
                    if (!fige && (a < limite || (retenu && !finImage))) continue;
                    // Plus rien ne part depuis 8 s, ou c'est anormalement long : l'imprimante attend.
                    if ((retenu || vuBouger || sur || a >= limite) && Patienter(false)) continue;
                    if (a < limite && !detache) continue;
                    arrete = true; CancelIoEx(h, ov); break;
                }
                ok = GetOverlappedResult(h, ov, out w, true);
                e = ok ? 0 : Marshal.GetLastWin32Error();
                if (!ok) w = (int)Marshal.ReadIntPtr(ov, IntPtr.Size).ToInt64();         // partis avant l'arret
                if ((arrete || tranche) && !ok && file > 0 && file <= n) w = Math.Max(w, n - file);
            }
            enEcriture = false;
            if (!ok && (arrete || tranche || e == 995))
            {
                // Combien d'octets l'imprimante a-t-elle vraiment recus ? Certains pilotes repondent 0.
                long c = Partis();
                if (depart >= 0 && c >= 0 && (c != depart || (sur && w == 0))) w = (int)Math.Min((uint)n, unchecked((uint)c - (uint)depart)); else exact = false;
            }
            w = Math.Max(0, Math.Min(w, n));
            codeEcriture = arrete && w < n ? 258 : e;
            if (w == n && !ok && arrete) codeEcriture = 0;
            if (tranche) codeEcriture = exact ? 0 : 258;
            return w;
        }
        finally { enEcriture = false; CloseHandle(ev); Marshal.FreeHGlobal(ov); g.Free(); }
    }

    // ---- la connexion ouverte par la caisse ----

    // Fil qui lit le nom d'un objet : certains tubes bloquent la question, le fil est
    // alors abandonne (des qu'il se debloque, il note la reponse et rend sa copie).
    sealed class Sonde
    {
        readonly AutoResetEvent va = new AutoResetEvent(false), fait = new AutoResetEvent(false);
        readonly object verrou = new object(); IntPtr h; string nom, cle; bool morte, occupee;
        public Sonde() { Thread t = new Thread(Boucle); t.IsBackground = true; t.Start(); }
        void Boucle()
        {
            IntPtr t = Marshal.AllocHGlobal(8192);
            while (true)
            {
                va.WaitOne();
                lock (verrou) if (morte) break;
                IntPtr x = h; string r = "";
                try
                {
                    int lu;
                    if (GetFileType(x) == 2 && NtQueryObject(x, 1, t, 8190, out lu) == 0)
                    {
                        int lg = (ushort)Marshal.ReadInt16(t);
                        IntPtr p = Marshal.ReadIntPtr(t, IntPtr.Size);
                        if (lg > 0 && p != IntPtr.Zero) r = Marshal.PtrToStringUni(p, lg / 2);
                    }
                }
                catch (Exception) { }
                lock (verrou) { occupee = false; if (morte) { if (cle != null) lock (Bloquantes) Tardives[cle] = r; CloseHandle(x); break; } nom = r; }
                fait.Set();
            }
            Marshal.FreeHGlobal(t);
        }
        // null = bloque : la sonde et sa copie sont abandonnees.
        public string Demander(IntPtr x, int ms, string c = null)
        {
            h = x; nom = ""; cle = c; occupee = true; va.Set();
            if (fait.WaitOne(ms)) return nom;
            lock (verrou) { if (!occupee) { fait.WaitOne(1000); return nom; } morte = true; return null; }
        }
        public void Fin() { lock (verrou) morte = true; va.Set(); }
    }

    static bool MemeNom(string a, string nt) { return a.Length > 0 && (a.Equals(nt, StringComparison.OrdinalIgnoreCase) || a.StartsWith(nt + "\\", StringComparison.OrdinalIgnoreCase)); }

    void Trouve(IntPtr copie, int pid)
    {
        h = copie; r.Pid = pid; r.MsRecherche = montre.ElapsedMilliseconds;
        try { using (Process q = Process.GetProcessById(pid)) r.Programme = q.ProcessName; } catch (Exception) { }
    }

    static IntPtr Liste(ref int taille)
    {
        while (true)
        {
            IntPtr t = Marshal.AllocHGlobal(taille); int rendu;
            int st = NtQuerySystemInformation(64, t, taille, out rendu);
            if (st == 0) return t;
            Marshal.FreeHGlobal(t);
            if (st != unchecked((int)0xC0000004)) throw new Exception("liste des programmes refusee (0x" + st.ToString("X8") + ")");
            taille = Math.Max(taille * 2, rendu + (1 << 20));
            if (taille <= 0 || taille > (512 << 20)) throw new Exception("liste des programmes trop longue");
        }
    }

    bool Trouver()
    {
        string nt = NomNt(port);
        if (nt.Length == 0) { r.Statut = "erreur"; r.Raison = port + " n'existe pas"; return false; }
        Sonde s = new Sonde();
        IntPtr tampon = IntPtr.Zero, nul = Rien;
        Dictionary<int, IntPtr> ouverts = new Dictionary<int, IntPtr>();
        try
        {
            long[] v; bool connue;
            lock (Connues) connue = Connues.TryGetValue(port, out v);
            if (connue)
            {
                IntPtr p = OpenProcess(0x0040, false, (int)v[0]), c = IntPtr.Zero;
                if (p != IntPtr.Zero) { if (!DuplicateHandle(p, new IntPtr(v[1]), GetCurrentProcess(), out c, 0, false, 2)) c = IntPtr.Zero; CloseHandle(p); }
                if (c != IntPtr.Zero)
                {
                    string n = s.Demander(c, 1500);
                    if (n == null) s = new Sonde();
                    else if (MemeNom(n, nt)) { Trouve(c, (int)v[0]); return true; }
                    else CloseHandle(c);
                }
                lock (Connues) Connues.Remove(port);
            }

            Dictionary<int, string> noms = new Dictionary<int, string>();
            foreach (Process q in Process.GetProcesses()) { try { noms[q.Id] = q.ProcessName; } catch (Exception) { } finally { q.Dispose(); } }
            int moi; using (Process q = Process.GetCurrentProcess()) moi = q.Id;
            nul = CreateFile("NUL", 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);        // sert a reconnaitre le type "fichier"
            int taille = 8 << 20;
            tampon = Liste(ref taille);
            int ps = IntPtr.Size, pas = 3 * ps + 16;
            long debut = tampon.ToInt64() + 2L * ps, nb = Marshal.ReadIntPtr(tampon).ToInt64();
            int type = -1;
            for (long i = 0; i < nb && type < 0; i++)
            {
                IntPtr e = new IntPtr(debut + i * pas);
                if (Marshal.ReadIntPtr(e, ps).ToInt64() == moi && Marshal.ReadIntPtr(e, 2 * ps) == nul) type = (ushort)Marshal.ReadInt16(e, 3 * ps + 6);
            }
            List<string> refus = new List<string>(); int muettes = 0;
            Dictionary<string, long[]> lentes = new Dictionary<string, long[]>();
            lock (Bloquantes) { foreach (string k in Tardives.Keys) Bloquantes.Remove(k); Tardives.Clear(); }
            for (long i = 0; i < nb; i++)
            {
                IntPtr e = new IntPtr(debut + i * pas);
                int pid = (int)Marshal.ReadIntPtr(e, ps).ToInt64();
                if (pid == moi || pid <= 4) continue;
                if (type >= 0 && (ushort)Marshal.ReadInt16(e, 3 * ps + 6) != type) continue;
                if ((Marshal.ReadInt32(e, 3 * ps) & 2) == 0) continue;                       // pas ouvert en ecriture
                IntPtr p;
                if (!ouverts.TryGetValue(pid, out p))
                {
                    string nom; if (!noms.TryGetValue(pid, out nom)) nom = "?";
                    p = IntPtr.Zero;
                    if (!Exclus.Contains(nom)) { p = OpenProcess(0x0040, false, pid); if (p == IntPtr.Zero && !refus.Contains(nom)) refus.Add(nom); }
                    ouverts[pid] = p;
                }
                if (p == IntPtr.Zero) continue;
                IntPtr val = Marshal.ReadIntPtr(e, 2 * ps), c;
                string cle = pid + ":" + val.ToInt64();
                lock (Bloquantes) if (Bloquantes.Contains(cle)) { muettes++; continue; }
                if (!DuplicateHandle(p, val, GetCurrentProcess(), out c, 0, false, 2)) continue;
                Etape(20000);
                string n = s.Demander(c, 200, cle);
                if (n == null) { lock (Bloquantes) Bloquantes.Add(cle); lentes[cle] = new long[] { pid, val.ToInt64() }; muettes++; s = new Sonde(); continue; }
                if (!MemeNom(n, nt)) { CloseHandle(c); continue; }
                lock (Connues) Connues[port] = new long[] { pid, val.ToInt64() };
                Trouve(c, pid);
                return true;
            }
            // Un logiciel de caisse qui interroge sans arret son imprimante repond parfois plus tard :
            // on attend un peu, et on verifie encore avant de s'en servir.
            for (int essai = 0; essai < 60 && lentes.Count > 0; essai++)
            {
                string trouvee = null;
                lock (Bloquantes) foreach (string k in new List<string>(lentes.Keys)) { string n; if (Tardives.TryGetValue(k, out n)) { if (MemeNom(n, nt)) trouvee = k; else lentes.Remove(k); } }
                if (trouvee == null) { Thread.Sleep(50); continue; }
                long[] q = lentes[trouvee]; lentes.Remove(trouvee);
                IntPtr p = ouverts[(int)q[0]], c;
                if (p == IntPtr.Zero || !DuplicateHandle(p, new IntPtr(q[1]), GetCurrentProcess(), out c, 0, false, 2)) continue;
                Etape(20000);
                string m = s.Demander(c, 3000);
                if (m == null) { s = new Sonde(); continue; }
                if (!MemeNom(m, nt)) { CloseHandle(c); continue; }
                lock (Connues) Connues[port] = q;
                Trouve(c, (int)q[0]);
                return true;
            }
            r.MsRecherche = montre.ElapsedMilliseconds;
            r.Refuses = string.Join(", ", refus.ToArray());
            // Le port a pu etre rendu entre-temps.
            IntPtr l = CreateFile("\\\\.\\" + port, 0xC0000000, 0, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
            if (l != Rien) { CloseHandle(l); r.Statut = "libre"; return false; }
            r.Statut = refus.Count > 0 ? "refuse" : "introuvable";
            r.Raison = "le programme qui garde " + port + " n'a pas ete trouve (" + muettes + " connexion(s) sans reponse)";
            return false;
        }
        finally
        {
            foreach (IntPtr p in ouverts.Values) if (p != IntPtr.Zero) CloseHandle(p);
            if (nul != Rien) CloseHandle(nul);
            if (tampon != IntPtr.Zero) Marshal.FreeHGlobal(tampon);
            s.Fin();
        }
    }
}

// Un clic dans la fenetre noire la fige ("selection") et plus rien ne s'imprime : on coupe ce mode.
public static class RapideFenetre
{
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
    [DllImport("kernel32.dll")] static extern bool GetConsoleMode(IntPtr h, out uint m);
    [DllImport("kernel32.dll")] static extern bool SetConsoleMode(IntPtr h, uint m);
    public static bool SansSelection()
    {
        IntPtr h = GetStdHandle(-10); uint m;
        return GetConsoleMode(h, out m) && SetConsoleMode(h, (m & ~0x40u) | 0x80u);
    }
}
