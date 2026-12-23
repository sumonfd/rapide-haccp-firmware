# =====================================================================
#  RAPIDE HACCP - Passerelle d'impression  (version 3.7)
#
#  Partage l'imprimante thermique de la caisse sur le reseau local, pour
#  que l'application RAPIDE HACCP imprime les etiquettes DLC sans
#  imprimante supplementaire.
#
#  L'application envoie des commandes ESC/POS brutes sur le port TCP 9100.
#  Ce script ecoute ce port et transmet les octets, tels quels, a
#  l'imprimante : file Windows (mode RAW), port COM, ou imprimante reseau.
#
#  Version 2 : le script trouve tout seul le bon chemin vers l'imprimante.
#    - demande une fois les droits administrateur (pare-feu, pilote)
#    - ouvre le port 9100 dans le pare-feu Windows (reseau local)
#    - cherche : files Windows, ports USB sans pilote, ports COM (avec
#      detection automatique de la vitesse), imprimantes reseau (port 9100)
#    - imprime "TEST 1", "TEST 2"... et demande seulement :
#      "Un ticket 'TEST n' est-il sorti ? [o/N]"  (Entree = non)
#    - attend que le logiciel de caisse libere le port COM (20 s maxi)
#    - verifie toute la chaine en s'envoyant un ticket "Passerelle OK"
#
#  Lancement : double-cliquez sur RAPIDE-Imprimante.bat
#  Arret     : fermez la fenetre, ou Ctrl + C
#
#  Version 3.4 (10/11/2026) : on ne derange jamais le logiciel de caisse.
#    - l'imprimante a tickets est cherchee D'ABORD sur le reseau (sa prise
#      Ethernet) : la caisse garde son port COM / USB, rien a regler chez elle
#    - 'RAPIDE Partage' n'est plus cree tout seul (dernier recours, sur demande)
#
#  Version 3.6 (20/11/2026) : port virtuel (com0com), retire en 3.7 : il ne pouvait
#    pas s'installer, et l'impression par la connexion de la caisse le remplace.
#
#  Version 3.7 (23/12/2026) : UN double-clic regle tout.
#    - la caisse garde le port COM toute la journee : on imprime par la connexion
#      qu'elle a deja ouverte (RapidePort). Ni pilote, ni cable, ni reglage : la
#      caisse n'est pas touchee, et les etiquettes passent entre deux tickets
#    - la passerelle tourne en arriere-plan (tache Windows), sans fenetre a laisser
#      ouverte ; elle remplace les anciennes versions encore en marche
#    - jamais deux fois la meme etiquette (imprimante lente, plus de papier)
#    - images allegees de moitie sur les ports serie
#    Desinstaller-Imprimante.bat enleve tout ce que ce programme a ajoute.
#
#  Options (utilisees par l'installateur RAPIDE HACCP Caisse) :
#    -Auto        demarrage automatique avec Windows : pas de question,
#                 pas d'essai, pas de demande d'autorisation
#    -ConfigOnly  trouver l'imprimante + ticket de test, puis quitter
#    -Manuel      ancienne recherche avec questions (par defaut, depuis le
#                 08/11/2026 : reglage TOUT AUTOMATIQUE, imprimante a tickets
#                 seulement, aucune question)
#  Options internes :
#    -ConfigDir   dossier de configuration (transmis lors de la relance en
#                 administrateur, pour garder celui de l'utilisateur)
#    -NoElevate   ne pas demander les droits administrateur
#    -Bibliotheque  charge seulement les fonctions (Diagnostic-Imprimante)
#
#  Fichiers : %APPDATA%\RapideHACCP\imprimante.txt   imprimante choisie
#             %APPDATA%\RapideHACCP\passerelle.log   journal (1 Mo maxi)
#             (installee en arriere-plan : %ProgramData%\RapideHACCP\reglages)
#  Valeurs possibles dans imprimante.txt :
#    POS-80               nom d'une file d'impression Windows (mode RAW)
#    COM3@115200          port serie (ou USB virtuel) et sa vitesse
#    COM3                 idem, 9600 bauds (ancien format)
#    ip:192.168.1.50      imprimante reseau, port 9100
#    ip:192.168.1.50:9101 imprimante reseau, autre port
#
#  Ecrit pour Windows PowerShell 5.1 (Windows 10 / 11).
#  Textes en ASCII seulement : la console Windows abime les accents.
# =====================================================================

param(
    [switch]$Auto,
    [switch]$ConfigOnly,
    [string]$ConfigDir = '',
    [switch]$NoElevate,
    [switch]$Manuel,
    [switch]$Bibliotheque,
    [switch]$Desinstaller
)

$ErrorActionPreference = 'Stop'
$Script:Version   = '3.7'
$Port             = 9100
$Script:NomRegle  = 'RAPIDE HACCP - imprimante'
$Script:NomFileCreee = 'Imprimante thermique RAPIDE'
# Mode partage (v2.1) : une imprimante Windows "RAPIDE Partage" dont le port
# est 127.0.0.1:9100, c'est-a-dire cette passerelle. Le logiciel de caisse
# imprime dessus, la passerelle transmet a la vraie imprimante, et le port
# COM n'est plus garde ouvert par personne : caisse et etiquettes passent
# l'un apres l'autre par le meme chemin.
$Script:NomPartage  = 'RAPIDE Partage'
# Envoi du rapport de diagnostic au support RAPIDE HACCP (cle publique, lecture
# seule cote serveur pour l'administrateur ; 100 Ko max, 20 par heure).
$Script:UrlSupport  = 'http://127.0.0.1:9/essai'
$Script:CleSupport  = 'essai'
$Script:PortPartage = 'RAPIDE_PARTAGE_9100'
$Script:Vitesses  = @(9600, 19200, 38400, 57600, 115200)
$Script:MaxEssais = 6
$Script:DerniereErreur = ''
$Script:PortsOccupes = @{}
# v3.4 : la caisse garde son port COM et aucune route reseau n'existe.
$Script:CaisseGardePort = $false
$Script:ProchaineRechercheReseau = (Get-Date)

if (-not $ConfigDir) { $ConfigDir = Join-Path $env:APPDATA 'RapideHACCP' }
$cfgDir  = $ConfigDir
$Script:CfgUtilisateur = $cfgDir
$cfgFile = Join-Path $cfgDir 'imprimante.txt'
$logFile = Join-Path $cfgDir 'passerelle.log'
try { if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null } } catch {}

# ---------------------------------------------------------------------
# Envoi RAW au spouleur Windows (winspool)
# ---------------------------------------------------------------------
if (-not ('RapideRawPrinter' -as [type])) {
Add-Type @'
using System;
using System.Runtime.InteropServices;

public class RapideRawPrinter
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public class DOCINFO
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string pDocName;
        [MarshalAs(UnmanagedType.LPWStr)] public string pOutputFile;
        [MarshalAs(UnmanagedType.LPWStr)] public string pDataType;
    }

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool OpenPrinter(string src, out IntPtr hPrinter, IntPtr pd);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool ClosePrinter(IntPtr hPrinter);
    // StartDocPrinter renvoie le numero du travail (0 = echec).
    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern int StartDocPrinter(IntPtr hPrinter, int level,
        [In, MarshalAs(UnmanagedType.LPStruct)] DOCINFO di);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool EndDocPrinter(IntPtr hPrinter);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool StartPagePrinter(IntPtr hPrinter);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool EndPagePrinter(IntPtr hPrinter);
    [DllImport("winspool.drv", SetLastError = true)]
    public static extern bool WritePrinter(IntPtr hPrinter, IntPtr pBytes,
        int dwCount, out int dwWritten);

    public static int LastError = 0;
    public static int LastJobId = 0;

    // Envoie les octets bruts (ESC/POS) directement au spouleur, en mode RAW.
    // Le pilote ne doit rien reinterpreter : l'etiquette est deja une trame
    // raster "GS v 0" produite par l'application.
    public static bool SendBytes(string printerName, byte[] bytes)
    {
        LastError = 0;
        LastJobId = 0;
        IntPtr hPrinter;
        if (!OpenPrinter(printerName, out hPrinter, IntPtr.Zero))
        {
            LastError = Marshal.GetLastWin32Error();
            return false;
        }

        DOCINFO di = new DOCINFO();
        di.pDocName  = "RAPIDE HACCP - etiquette DLC";
        di.pDataType = "RAW";

        bool ok = false;
        try
        {
            int job = StartDocPrinter(hPrinter, 1, di);
            if (job != 0)
            {
                LastJobId = job;
                if (StartPagePrinter(hPrinter))
                {
                    IntPtr p = Marshal.AllocCoTaskMem(bytes.Length);
                    try
                    {
                        Marshal.Copy(bytes, 0, p, bytes.Length);
                        int written;
                        ok = WritePrinter(hPrinter, p, bytes.Length, out written);
                        if (!ok) LastError = Marshal.GetLastWin32Error();
                        else if (written != bytes.Length) { ok = false; LastError = 0; }
                    }
                    finally { Marshal.FreeCoTaskMem(p); }
                    EndPagePrinter(hPrinter);
                }
                else LastError = Marshal.GetLastWin32Error();
                EndDocPrinter(hPrinter);
            }
            else LastError = Marshal.GetLastWin32Error();
        }
        finally { ClosePrinter(hPrinter); }
        return ok;
    }
}
'@
}

# ---------------------------------------------------------------------
# v3.7 - Ports serie et images (voir les commentaires dans le code)
# ---------------------------------------------------------------------
$Script:PortsOk = $true
if (-not ('RapidePort' -as [type])) {
try {
Add-Type -ErrorAction Stop @'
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
'@
} catch { $Script:PortsOk = $false; $Script:ErreurPorts = [string]$_.Exception.Message }
}

# ---------------------------------------------------------------------
# Outils : console, journal, texte
# ---------------------------------------------------------------------
function Say([string]$Texte = '', [string]$Couleur = 'White') {
    Write-Host $Texte -ForegroundColor $Couleur
}

# Retire les accents (la console et l'imprimante en mode texte les abiment).
function ConvertTo-Ascii([string]$s) {
    if (-not $s) { return '' }
    $d = $s.Normalize([System.Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $d.ToCharArray()) {
        $cat = [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($c)
        if ($cat -eq [System.Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        $n = [int]$c
        if ($n -ge 32 -and $n -lt 127) { [void]$sb.Append($c) }
        elseif ($n -eq 0x2019 -or $n -eq 0x2018) { [void]$sb.Append("'") }
        else { [void]$sb.Append(' ') }
    }
    return $sb.ToString().Trim()
}

# Message lisible d'une erreur PowerShell ou d'une exception .NET.
function Get-Raison($x) {
    try {
        if ($x -is [System.Management.Automation.ErrorRecord]) { $x = $x.Exception }
        if ($x -is [System.Exception]) { return (ConvertTo-Ascii $x.GetBaseException().Message) }
        return (ConvertTo-Ascii ([string]$x))
    } catch { return 'erreur inconnue' }
}

function Test-AccesRefuse($x) {
    try {
        if ($x -is [System.Management.Automation.ErrorRecord]) { $x = $x.Exception }
        if ($x -is [System.Exception]) { return ($x.GetBaseException() -is [System.UnauthorizedAccessException]) }
    } catch {}
    return $false
}

# Journal %APPDATA%\RapideHACCP\passerelle.log, renomme en .log.1 a 1 Mo.
function Write-Journal([string]$Message) {
    try {
        if (Test-Path $logFile) {
            if ((Get-Item $logFile).Length -gt 1MB) {
                $ancien = $logFile + '.1'
                if (Test-Path $ancien) { [System.IO.File]::Delete($ancien) }
                [System.IO.File]::Move($logFile, $ancien)
            }
        }
        $ligne = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + (ConvertTo-Ascii $Message) + "`r`n"
        [System.IO.File]::AppendAllText($logFile, $ligne, [System.Text.Encoding]::UTF8)
    } catch {}
}

function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-MessageWin32([int]$Code) {
    if ($Code -eq 0) { return 'envoi incomplet ou erreur inconnue' }
    $m = ''
    try { $m = (New-Object System.ComponentModel.Win32Exception $Code).Message } catch {}
    $aide = ''
    if ($Code -eq 1801) { $aide = 'file d''impression introuvable' }
    elseif ($Code -eq 1804) { $aide = 'le pilote refuse le mode RAW (pilote type v4 / XPS)' }
    elseif ($Code -eq 5) { $aide = 'acces refuse' }
    elseif ($Code -eq 1722 -or $Code -eq 1706) { $aide = 'service Spouleur d''impression arrete' }
    elseif ($Code -eq 1797) { $aide = 'pilote d''imprimante inconnu' }
    $t = "code $Code"
    if ($aide) { $t += " - $aide" }
    if ($m) { $t += " ($m)" }
    return (ConvertTo-Ascii $t)
}

# ---------------------------------------------------------------------
# Tickets ESC/POS
# ---------------------------------------------------------------------
# Construit une etiquette de test en ESC/POS.
# Texte en ASCII uniquement : le mode texte ESC/POS ne gere pas les accents
# de maniere fiable d'une imprimante a l'autre. Les vraies etiquettes, elles,
# sont envoyees par l'application sous forme d'image raster (GS v 0), ou les
# accents et le rouge de la DLC sortent parfaitement.
function Get-EtiquetteTest {
    param([string]$Imprimante, [string[]]$Adresses, [int]$Port, [string]$Message = 'Impression OK')

    $octets = New-Object System.Collections.Generic.List[byte]
    function Ajouter([byte[]]$b) { $octets.AddRange($b) }
    function Texte([string]$t) {
        Ajouter ([System.Text.Encoding]::ASCII.GetBytes((ConvertTo-Ascii $t) + "`n"))
    }

    Ajouter @(0x1B,0x40)            # ESC @   initialisation
    Ajouter @(0x1B,0x61,0x01)       # ESC a 1 centre
    Ajouter @(0x1D,0x21,0x11)       # GS ! 11 double hauteur + largeur
    Texte "RAPIDE HACCP"
    Ajouter @(0x1D,0x21,0x00)       # GS ! 00 taille normale
    Texte "Passerelle d'impression"
    Texte "------------------------"
    Ajouter @(0x1B,0x61,0x00)       # ESC a 0 aligne a gauche
    Texte ("Imprimante : " + $Imprimante)
    foreach ($a in $Adresses) {
        Texte ("Adresse    : " + $a + "  port " + $Port)
    }
    Texte ("Date       : " + (Get-Date).ToString('dd/MM/yyyy HH:mm'))
    Ajouter @(0x1B,0x61,0x01)
    Texte ""
    Ajouter @(0x1B,0x45,0x01)       # ESC E 1 gras
    Ajouter @(0x1D,0x21,0x11)
    Texte $Message
    Ajouter @(0x1D,0x21,0x00)
    Ajouter @(0x1B,0x45,0x00)       # ESC E 0 fin gras
    Texte ""
    Texte "Saisissez l'adresse ci-dessus dans"
    Texte "Reglages > Imprimante thermique"

    Ajouter @(0x1B,0x61,0x00)       # ESC a 0 : on rend l'imprimante comme on l'a trouvee
    Ajouter @(0x1B,0x64,0x04)       # ESC d 4 avance papier
    Ajouter @(0x1D,0x56,0x41,0x03)  # GS V A 3 coupe partielle (ignore si pas de massicot)

    # La virgule empeche PowerShell de "derouler" le tableau : sans elle,
    # byte[] arriverait en object[] et la trame ESC/POS serait corrompue.
    return ,$octets.ToArray()
}

# Ticket d'essai court : un gros "TEST n" et le chemin essaye.
function Get-TicketEssai([int]$Numero, [string]$Methode) {
    $o = New-Object System.Collections.Generic.List[byte]
    $o.AddRange([byte[]](0x1B,0x40))           # ESC @ (vide aussi le tampon)
    $o.AddRange([byte[]](0x1B,0x61,0x01))      # centre
    $o.AddRange([byte[]](0x1D,0x21,0x33))      # GS ! 33 : 4 x largeur, 4 x hauteur
    $o.AddRange([System.Text.Encoding]::ASCII.GetBytes("TEST $Numero`n"))
    $o.AddRange([byte[]](0x1D,0x21,0x00))
    $o.AddRange([System.Text.Encoding]::ASCII.GetBytes("RAPIDE HACCP`n" + (ConvertTo-Ascii $Methode) + "`n"))
    $o.AddRange([byte[]](0x1B,0x61,0x00))      # a gauche : comme on l'a trouvee
    $o.AddRange([byte[]](0x1B,0x64,0x03))      # avance 3 lignes
    $o.AddRange([byte[]](0x1D,0x56,0x41,0x03)) # coupe
    return ,$o.ToArray()
}

# ---------------------------------------------------------------------
# Decouverte : files Windows
# ---------------------------------------------------------------------
$Script:RegexVirtuelle = '(?i)Microsoft Print to PDF|Microsoft XPS|XPS Document|OneNote|\bFax\b|Send To|Envoyer vers|Adobe PDF|\bPDF|PDFCreator|CutePDF|doPDF|Bullzip|Foxit|AnyDesk|TeamViewer|Snagit|Remote Desktop|Bureau a distance|redirig|redirected|Root Print Queue|Nitro'
$Script:RegexPortVirtuel = '(?i)^(PORTPROMPT:|SHRFAX:|nul:?$|XPSPort:|FILE:|TS\d+|AnyDesk|Microsoft\.Office|Ne\d\d:)'
$Script:RegexThermique = '(?i)\bPOS\b|POS[- ]?(58|80)|\b(58|80)\s?mm\b|\b(58|80)\b|thermal|thermique|receipt|ticket|caisse|\bTM-|Epson TM|Xprinter|\bXP-|\bStar\b|\bTSP|Rongta|\bRP\d{3}|HPRT|Bixolon|\bSRP-|Citizen|\bCT-S|Sewoo|Munbyn|Netum|Posiflex|Aures|SNBC|Generic\s*/\s*Text Only|Text Only|Texte seul|ESC/?POS'
$Script:RegexBureau = '(?i)LaserJet|OfficeJet|DeskJet|\bENVY\b|\bHP\b|Canon|Brother|Lexmark|Kyocera|Ricoh|Samsung|Xerox|Konica|Sharp|\bDell\b|\bOKI\b|Pantum|EPSON\s+(XP|ET|WF|L)-?\d'
$Script:RegexPortUsb = '(?i)^(USB\d|TMUSB|ESDPRT|USBPRN|DOT4)'

# Toutes les files d'impression, avec port, pilote et "par defaut".
# Deux methodes, car sur certains PC l'une des deux echoue (WMI en panne,
# ou module PrintManagement absent).
function Get-FilesImpression {
    $f = @()
    $defaut = ''
    try {
        $d = Get-CimInstance Win32_Printer -Filter 'Default=TRUE' -ErrorAction Stop | Select-Object -First 1
        if ($d) { $defaut = [string]$d.Name }
    } catch {}
    try {
        $f = @(Get-Printer -ErrorAction Stop | ForEach-Object {
            [pscustomobject]@{ Name = [string]$_.Name; Port = [string]$_.PortName; Driver = [string]$_.DriverName; Defaut = ([string]$_.Name -eq $defaut) } })
    } catch {}
    if ($f.Count -eq 0) {
        try {
            $f = @(Get-CimInstance Win32_Printer -ErrorAction Stop | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; Port = [string]$_.PortName; Driver = [string]$_.DriverName; Defaut = [bool]$_.Default } })
        } catch {}
    }
    return $f
}

# Note de 0 (ignoree) a ~95 pour une file Windows.
function Get-EvaluationFile($f) {
    $txt  = [string]$f.Name + ' ' + [string]$f.Driver
    $port = [string]$f.Port
    if ([string]$f.Name -eq $Script:NomPartage -or $port -eq $Script:PortPartage -or $port -match '^127\.0\.0\.1') {
        return [pscustomobject]@{ Score = 0; Note = 'c''est la passerelle elle-meme (mode partage)' }
    }
    if ($txt -match $Script:RegexVirtuelle -or $port -match $Script:RegexPortVirtuel) {
        return [pscustomobject]@{ Score = 0; Note = 'imprimante virtuelle, ignoree' }
    }
    $therm = ($txt -match $Script:RegexThermique)
    if (($txt -match $Script:RegexBureau) -and ($txt -notmatch '(?i)\bTM-|\bTSP|thermal|thermique|receipt|\bPOS\b')) {
        return [pscustomobject]@{ Score = 0; Note = 'imprimante de bureau, ignoree' }
    }
    $s = 10
    $notes = @()
    if ($therm) { $s += 45; $notes += 'nom d''imprimante a tickets' }
    if ($port -match $Script:RegexPortUsb) { $s += 20; $notes += 'USB' }
    elseif ($port -match '(?i)^COM\d+') { $s += 25; $notes += 'port serie' }
    elseif ($port -match '(?i)^LPT\d') { $s += 5; $notes += 'port parallele' }
    elseif ($port -match '\d{1,3}(\.\d{1,3}){3}|(?i)^IP_|^WSD') { $s += 10; $notes += 'reseau' }
    if ($f.Defaut) { $s += 10; $notes += 'imprimante par defaut' }
    return [pscustomobject]@{ Score = $s; Note = ($notes -join ', ') }
}

# Imprimante USB branchee mais SANS file d'impression : Windows la voit
# (port USB001, USB002...) mais aucun pilote n'a ete installe, donc elle
# n'apparait nulle part. On peut lui creer une file avec le pilote
# "Generic / Text Only" : il transmet les octets tels quels.
function Get-PortsUsbLibres {
    $utilises = @(Get-FilesImpression | ForEach-Object { $_.Port })
    $ports = @()
    try { $ports = @(Get-PrinterPort -ErrorAction Stop | Where-Object { $_.Name -like 'USB*' } | ForEach-Object { [string]$_.Name }) } catch {}
    if ($ports.Count -eq 0) {
        try { $ports += @((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports' -ErrorAction Stop).PSObject.Properties | Where-Object { $_.Name -like 'USB*' } | ForEach-Object { [string]$_.Name }) } catch {}
    }
    return @($ports | Sort-Object -Unique | Where-Object { $utilises -notcontains $_ })
}

# 09/11/2026 - AL MADINAH (Windows 10 IoT LTSC) : le pilote "Generic / Text Only"
# n'etait pas installe -> "The specified driver does not exist", le mode partage
# echouait. On l'installe depuis les fichiers de Windows, de 3 facons.
function Install-PiloteTexte {
    $nomPilote = 'Generic / Text Only'
    $ok = { try { return [bool](Get-PrinterDriver -Name $nomPilote -ErrorAction Stop) } catch { return $false } }
    if (& $ok) { return $true }
    try { Add-PrinterDriver -Name $nomPilote -ErrorAction Stop } catch { Write-Journal ("Pilote texte (1) : " + (Get-Raison $_)) }
    if (& $ok) { Write-Journal "Pilote 'Generic / Text Only' installe"; return $true }
    # 2. Depuis le magasin de pilotes de Windows (ntprint.inf / prnge001.inf).
    $infs = @()
    try {
        $infs = @(Get-ChildItem -Path (Join-Path $env:windir 'System32\DriverStore\FileRepository') -Recurse -Include 'prnge001.inf', 'ntprint.inf' -ErrorAction SilentlyContinue |
                  Select-Object -ExpandProperty FullName)
    } catch {}
    $infs += (Join-Path $env:windir 'inf\ntprint.inf')
    foreach ($inf in $infs) {
        if (-not (Test-Path $inf)) { continue }
        try { Add-PrinterDriver -Name $nomPilote -InfPath $inf -ErrorAction Stop } catch {}
        if (& $ok) { Write-Journal ("Pilote 'Generic / Text Only' installe depuis " + $inf); return $true }
    }
    # 3. L'assistant d'installation d'imprimante de Windows.
    $arg = 'printui.dll,PrintUIEntry /ia /m "{0}" /f "{1}"' -f $nomPilote, (Join-Path $env:windir 'inf\ntprint.inf')
    try { Start-Process -FilePath 'rundll32.exe' -ArgumentList $arg -Wait | Out-Null } catch {}
    Start-Sleep -Seconds 2
    if (& $ok) { Write-Journal "Pilote 'Generic / Text Only' installe (printui)"; return $true }
    Write-Journal "Pilote 'Generic / Text Only' introuvable sur ce PC"
    return $false
}

function New-FileThermique([string]$PortUsb) {
    $nom = $Script:NomFileCreee
    [void](Install-PiloteTexte)
    $existe = $null
    try { $existe = Get-Printer -Name $nom -ErrorAction Stop } catch {}
    if ($existe) {
        Set-Printer -Name $nom -PortName $PortUsb -ErrorAction Stop
        return $nom
    }
    try {
        Add-Printer -Name $nom -DriverName 'Generic / Text Only' -PortName $PortUsb -ErrorAction Stop
    } catch {
        $premiere = Get-Raison $_
        # Deuxieme methode : l'assistant d'installation de Windows (printui).
        $inf = Join-Path $env:windir 'inf\ntprint.inf'
        $arg = 'printui.dll,PrintUIEntry /if /b "{0}" /f "{1}" /r "{2}" /m "Generic / Text Only"' -f $nom, $inf, $PortUsb
        try { Start-Process -FilePath 'rundll32.exe' -ArgumentList $arg -Wait | Out-Null } catch {}
        Start-Sleep -Seconds 2
        $existe = $null
        try { $existe = Get-Printer -Name $nom -ErrorAction Stop } catch {}
        if (-not $existe) { throw ("creation de la file impossible : " + $premiere) }
    }
    return $nom
}

# ---------------------------------------------------------------------
# Decouverte : ports COM
# ---------------------------------------------------------------------
# Beaucoup d'imprimantes thermiques "sans marque" (POS-58, POS-80, Xprinter,
# Munbyn, Netum...) se presentent a Windows comme un port COM virtuel
# (puces CH340, PL2303, CP210x, ou USB CDC) et non comme une imprimante.
$Script:RegexComAutre = '(?i)Bluetooth|Modem|Active Management|\bAMT\b|\bSOL\b|Ingenico|Verifone|\bPAX\b|Worldline|\bTPE\b|paiement|payment|Balance|\bScale|Mettler|Bizerba|Dibal|Scanner|Douchette|Honeywell|Datalogic|\bGPS\b|Arduino|com0com'

function Get-PortsSerie {
    $r = @()
    $noms = @()
    try { $noms = @([System.IO.Ports.SerialPort]::GetPortNames() | ForEach-Object { ([string]$_).Trim([char]0).Trim() } | Sort-Object -Unique) } catch {}
    $pnp = @()
    try { $pnp = @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.Name -match '\(COM\d+\)' }) } catch {}
    foreach ($n in $noms) {
        if (-not $n) { continue }
        $d = $pnp | Where-Object { $_.Name -match ('\(' + $n + '\)') } | Select-Object -First 1
        $nom = $n
        $id = ''
        if ($d) { $nom = [string]$d.Name; $id = [string]$d.PNPDeviceID }
        $r += [pscustomobject]@{ Port = $n; Nom = (ConvertTo-Ascii $nom); Id = $id }
    }
    return $r
}

function New-PortSerie([string]$Nom, [int]$Baud) {
    $sp = New-Object System.IO.Ports.SerialPort -ArgumentList $Nom, $Baud, ([System.IO.Ports.Parity]::None), 8, ([System.IO.Ports.StopBits]::One)
    $sp.Handshake = [System.IO.Ports.Handshake]::None
    $sp.DtrEnable = $true
    $sp.RtsEnable = $true
    $sp.ReadTimeout = 400
    $sp.WriteTimeout = 3000
    return $sp
}

# Envoie DLE EOT 1 (etat en temps reel). Une imprimante ESC/POS repond un
# octet de la forme 0xx1xx10 : (octet AND 0x93) = 0x12. Rien ne s'imprime.
function Test-StatutEscPos($sp) {
    try { $sp.DiscardInBuffer() } catch {}
    $sp.Write([byte[]](0x10, 0x04, 0x01), 0, 3)
    $fin = (Get-Date).AddMilliseconds(450)
    while ((Get-Date) -lt $fin) {
        if ($sp.BytesToRead -gt 0) {
            $b = $sp.ReadByte()
            if (($b -band 0x93) -eq 0x12) { return $true }
        } else {
            Start-Sleep -Milliseconds 20
        }
    }
    return $false
}

# Ouvre le port et cherche la vitesse a laquelle l'imprimante repond.
# Etat : 'repond' (Baud trouve), 'muet', 'occupe' (garde ouvert par un autre
# programme), 'erreur'.
function Find-BaudCom([string]$Nom) {
    $sp = $null
    try { $sp = New-PortSerie $Nom 9600 } catch {
        return [pscustomobject]@{ Etat = 'erreur'; Baud = 0; Raison = (Get-Raison $_) }
    }
    try {
        $sp.Open()
    } catch {
        $err = $_
        try { $sp.Dispose() } catch {}
        if (Test-AccesRefuse $err) {
            $v = $null
            if ($Script:PortsOk) { try { $v = [RapidePort]::Voir($Nom) } catch {} }
            if ($v -and $v.Statut -eq 'ok') {
                return [pscustomobject]@{ Etat = 'occupe'; Baud = [int]$v.Bauds; Raison = ('garde par ' + (ConvertTo-Ascii $v.Programme) + ' ; impression possible par sa connexion'); Partage = $true; Programme = (ConvertTo-Ascii $v.Programme) }
            }
            $rv = 'garde ouvert par un autre programme (logiciel de caisse ?)'
            if ($v -and $v.Programme) { $rv = 'garde par ' + (ConvertTo-Ascii $v.Programme) + ' : ' + (ConvertTo-Ascii $v.Raison) }
            elseif ($v -and $v.Refuses) { $rv += ' ; programmes proteges : ' + (ConvertTo-Ascii $v.Refuses) }
            return [pscustomobject]@{ Etat = 'occupe'; Baud = 0; Raison = $rv; Partage = $false; Programme = '' }
        }
        return [pscustomobject]@{ Etat = 'erreur'; Baud = 0; Raison = (Get-Raison $err) }
    }
    try {
        foreach ($baud in $Script:Vitesses) {
            try { $sp.BaudRate = $baud } catch { continue }
            Start-Sleep -Milliseconds 60
            $ok = $false
            try { $ok = Test-StatutEscPos $sp } catch { $ok = $false }
            if ($ok) {
                # ESC @ : efface les octets parasites recus aux mauvaises vitesses.
                try { $sp.Write([byte[]](0x1B, 0x40), 0, 2); Start-Sleep -Milliseconds 100 } catch {}
                return [pscustomobject]@{ Etat = 'repond'; Baud = $baud; Raison = '' }
            }
        }
        return [pscustomobject]@{ Etat = 'muet'; Baud = 0; Raison = 'aucune reponse au signal d''etat ESC/POS' }
    } finally {
        try { $sp.Close() } catch {}
        try { $sp.Dispose() } catch {}
    }
}

# ---------------------------------------------------------------------
# Decouverte : reseau
# ---------------------------------------------------------------------
function Get-ReseauxLocaux {
    $r = @()
    $cfgs = @()
    try { $cfgs = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' -ErrorAction Stop) } catch {}
    foreach ($c in $cfgs) {
        $ips = @($c.IPAddress)
        $masques = @($c.IPSubnet)
        $gw = ''
        if ($c.DefaultIPGateway) { $gw = [string](@($c.DefaultIPGateway)[0]) }
        for ($i = 0; $i -lt $ips.Count; $i++) {
            $ip = [string]$ips[$i]
            if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { continue }
            if ($ip -like '127.*' -or $ip -like '169.254.*') { continue }
            $m = ''
            if ($i -lt $masques.Count) { $m = [string]$masques[$i] }
            $r += [pscustomobject]@{ Ip = $ip; Masque = $m; Passerelle = $gw; Description = (ConvertTo-Ascii ([string]$c.Description)) }
        }
    }
    return $r
}

# Plus la note est haute, plus l'adresse est probablement celle du Wi-Fi /
# reseau de la boutique (celle a saisir dans l'application).
function Get-ScoreIp($r) {
    $s = 0
    if ($r.Passerelle) { $s += 50 }
    if ($r.Ip -like '192.168.*') { $s += 30 }
    elseif ($r.Ip -like '10.*') { $s += 20 }
    elseif ($r.Ip -match '^172\.(1[6-9]|2\d|3[01])\.') { $s += 10 }
    if ($r.Description -match '(?i)virtual|vEthernet|Hyper-V|VMware|VirtualBox|\bTAP\b|Tailscale|ZeroTier|Hamachi|Loopback|WAN Miniport|Bluetooth|VPN') { $s -= 100 }
    if ($r.Ip -like '192.168.56.*') { $s -= 50 }
    # 09/11/2026 - adresse ajoutee par la passerelle pour joindre une imprimante
    # restee sur son adresse d'usine : jamais l'adresse a saisir dans l'app.
    if ($r.Ip -match '^192\.168\.(123|192)\.250$') { $s -= 60 }
    return $s
}

function Get-AdressesPc {
    return @(Get-ReseauxLocaux | Sort-Object -Property @{ Expression = { Get-ScoreIp $_ }; Descending = $true } | ForEach-Object { $_.Ip } | Select-Object -Unique)
}

# Cherche les appareils qui acceptent une connexion sur le port 9100 dans
# les reseaux /24 du PC. Toutes les connexions partent en meme temps
# (asynchrones) ; on attend au plus $DelaiMs.
function Find-ImprimantesReseau([int]$DelaiMs = 700) {
    $locaux = @(Get-ReseauxLocaux | Where-Object { (Get-ScoreIp $_) -gt -50 })
    $miennes = @($locaux | ForEach-Object { $_.Ip })
    $bases = @($locaux | ForEach-Object { (($_.Ip -split '\.')[0..2]) -join '.' } | Select-Object -Unique)
    if ($bases.Count -gt 4) { $bases = $bases[0..3] }
    $essais = New-Object System.Collections.ArrayList
    foreach ($b in $bases) {
        for ($h = 1; $h -le 254; $h++) {
            $ip = "$b.$h"
            if ($miennes -contains $ip) { continue }
            $c = New-Object System.Net.Sockets.TcpClient
            try {
                $ar = $c.BeginConnect([System.Net.IPAddress]::Parse($ip), $Port, $null, $null)
                [void]$essais.Add([pscustomobject]@{ Ip = $ip; Client = $c; Ar = $ar })
            } catch {
                try { $c.Close() } catch {}
            }
        }
    }
    $fin = (Get-Date).AddMilliseconds($DelaiMs)
    while ((Get-Date) -lt $fin) {
        $tous = $true
        foreach ($e in $essais) { if (-not $e.Ar.IsCompleted) { $tous = $false; break } }
        if ($tous) { break }
        Start-Sleep -Milliseconds 50
    }
    $trouves = @()
    foreach ($e in $essais) {
        if ($e.Ar.IsCompleted) {
            try {
                $e.Client.EndConnect($e.Ar)
                if ($e.Client.Connected) { $trouves += $e.Ip }
            } catch {}
        }
        try { $e.Client.Close() } catch {}
    }
    return $trouves
}

# ---------------------------------------------------------------------
# Decouverte : appareils USB sans pilote (information)
# ---------------------------------------------------------------------
$Script:FabricantsUsb = @{
    '04B8' = 'Epson'; '0519' = 'Star Micronics'; '1504' = 'Bixolon'; '0DD4' = 'Custom';
    '154F' = 'SNBC'; '0416' = 'Winbond (imprimantes POS-58 / POS-80 generiques)';
    '0483' = 'STMicroelectronics (imprimantes generiques)'; '28E9' = 'GigaDevice (imprimantes generiques)';
    '1FC9' = 'NXP (imprimantes generiques)'; '0FE6' = 'puce courante d''imprimantes generiques';
    '1A86' = 'QinHeng CH340 (USB-serie)'; '067B' = 'Prolific (USB-serie)';
    '10C4' = 'Silicon Labs (USB-serie)'; '0403' = 'FTDI (USB-serie)'
}

function Get-VidUsb([string]$Id) {
    if ($Id -match 'VID_([0-9A-Fa-f]{4})') { return $Matches[1].ToUpper() }
    return ''
}

function Get-NomFabricant([string]$Vid) {
    if ($Vid -and $Script:FabricantsUsb.ContainsKey($Vid)) { return $Script:FabricantsUsb[$Vid] }
    return ''
}

function Get-UsbSansPilote {
    try {
        return @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object {
            $_.PNPDeviceID -like 'USB*' -and $_.ConfigManagerErrorCode -ne 0 })
    } catch { return @() }
}

# ---------------------------------------------------------------------
# Decouverte complete -> candidats notes
# ---------------------------------------------------------------------
function New-Candidat([string]$Type, [string]$Libelle, [int]$Score, [string]$Cible) {
    return [pscustomobject]@{
        Type = $Type; Libelle = $Libelle; Score = $Score; Cible = $Cible
        Confirme = $false; Port = ''; Baud = 0; Ordre = 0; Partage = $false; Programme = ''
    }
}

function Get-Decouverte([bool]$EstAdmin, [bool]$AvecReseau = $true, [bool]$Afficher = $true, [bool]$SonderCom = $true) {
    $d = @{
        Candidats = New-Object System.Collections.ArrayList
        Files = @(); Com = @(); UsbLibres = @(); SansPilote = @(); Reseau = @()
    }
    $ordre = 0
    if ($Afficher) { Say "  Recherche de l'imprimante..." 'White' }

    # 1. Files Windows
    $comCouverts = @{}
    foreach ($f in @(Get-FilesImpression)) {
        $ev = Get-EvaluationFile $f
        $d.Files += [pscustomobject]@{ Name = $f.Name; Port = $f.Port; Driver = $f.Driver; Defaut = $f.Defaut; Score = $ev.Score; Note = $ev.Note }
        if ($ev.Score -le 0) { continue }
        if ($f.Port -match '(?i)^(COM\d+):?$') { $comCouverts[$Matches[1].ToUpper()] = $f.Name }
        $lib = "File Windows '{0}' ({1})" -f (ConvertTo-Ascii $f.Name), $f.Port
        $c = New-Candidat 'file' $lib $ev.Score $f.Name
        $ordre++; $c.Ordre = $ordre
        [void]$d.Candidats.Add($c)
    }
    if ($Afficher) { Say ("    - files d'impression Windows : {0} (dont {1} utilisable(s))" -f $d.Files.Count, @($d.Files | Where-Object { $_.Score -gt 0 }).Count) 'Gray' }

    # 2. Ports USB d'imprimante sans file
    $d.UsbLibres = @(Get-PortsUsbLibres)
    foreach ($p in $d.UsbLibres) {
        $lib = "Imprimante USB sans pilote sur $p : creer sa file 'Generic / Text Only'"
        if (-not $EstAdmin) { $lib += ' (droits administrateur necessaires)' }
        $c = New-Candidat 'usbport' $lib 45 ''
        $c.Port = $p
        $ordre++; $c.Ordre = $ordre
        [void]$d.Candidats.Add($c)
    }
    if ($Afficher -and $d.UsbLibres.Count -gt 0) { Say ("    - port(s) USB d'imprimante sans pilote : {0}" -f ($d.UsbLibres -join ', ')) 'Gray' }

    # 3. Ports COM
    foreach ($sp in @(Get-PortsSerie)) {
        $info = [pscustomobject]@{ Port = $sp.Port; Nom = $sp.Nom; Etat = ''; Baud = 0; Raison = ''; File = '' }
        if ($comCouverts.ContainsKey($sp.Port.ToUpper())) { $info.File = $comCouverts[$sp.Port.ToUpper()] }
        if ($sp.Nom -match $Script:RegexComAutre) {
            $info.Etat = 'ignore'; $info.Raison = 'pas une imprimante (Bluetooth, modem, terminal de paiement, balance...)'
            $d.Com += $info
            if ($Afficher) { Say ("    - {0} : ignore ({1})" -f $sp.Nom, $info.Raison) 'DarkGray' }
            continue
        }
        if ($SonderCom) {
            $p = Find-BaudCom $sp.Port
            $info.Etat = $p.Etat; $info.Baud = $p.Baud; $info.Raison = $p.Raison
        } else {
            $info.Etat = 'non teste'
        }
        $d.Com += $info
        $couvert = ($info.File -ne '')
        if ($info.Etat -eq 'repond') {
            $s = 100
            if ($couvert) { $s = 80 }
            $c = New-Candidat 'com' ("{0} a {1} bauds (l'imprimante a repondu)" -f $sp.Nom, $info.Baud) $s ("{0}@{1}" -f $sp.Port, $info.Baud)
            $c.Port = $sp.Port; $c.Baud = $info.Baud; $c.Confirme = $true
            $ordre++; $c.Ordre = $ordre
            [void]$d.Candidats.Add($c)
            if ($Afficher) { Say ("    - {0} : imprimante detectee a {1} bauds" -f $sp.Nom, $info.Baud) 'Green' }
        } elseif ($info.Etat -eq 'occupe') {
            $Script:PortsOccupes[$sp.Port] = $true
            $s = 50
            if ($couvert) { $s = 40 }
            if ($SonderCom -and $p.Partage) {
                $c = New-Candidat 'com' ("{0} a {1} bauds, par la connexion de {2}" -f $sp.Nom, $p.Baud, $p.Programme) ($s + 10) ("{0}@{1}" -f $sp.Port, $p.Baud)
                $c.Port = $sp.Port; $c.Baud = $p.Baud; $c.Partage = $true; $c.Programme = $p.Programme
            } else {
                $c = New-Candidat 'com' ("{0} (occupe par un autre programme : on attendra qu'il le libere)" -f $sp.Nom) $s $sp.Port
                $c.Port = $sp.Port; $c.Baud = 0
            }
            $ordre++; $c.Ordre = $ordre
            [void]$d.Candidats.Add($c)
            if ($Afficher) { Say ("    - {0} : {1}" -f $sp.Nom, $info.Raison) 'Yellow' }
        } elseif ($info.Etat -eq 'muet' -or $info.Etat -eq 'non teste') {
            $bonus = 0
            if ($sp.Nom -match '(?i)CH340|CH341|Prolific|PL2303|CP210|Silicon Labs|FTDI|USB Serial|USB-SERIAL|serie USB|Serial Device|POS|Printer|Imprimante') { $bonus = 5 }
            foreach ($vb in @(@(9600, 22), @(115200, 18))) {
                $c = New-Candidat 'com' ("{0} a {1} bauds" -f $sp.Nom, $vb[0]) ($vb[1] + $bonus) ("{0}@{1}" -f $sp.Port, $vb[0])
                $c.Port = $sp.Port; $c.Baud = $vb[0]
                $ordre++; $c.Ordre = $ordre
                [void]$d.Candidats.Add($c)
            }
            if ($Afficher) { Say ("    - {0} : libre, pas de reponse (sera essaye)" -f $sp.Nom) 'Gray' }
        } else {
            if ($Afficher) { Say ("    - {0} : erreur ({1})" -f $sp.Nom, $info.Raison) 'DarkGray' }
        }
    }

    # 4. Reseau
    if ($AvecReseau) {
        if ($Afficher) { Say "    - recherche d'imprimantes reseau (port 9100)..." 'Gray' }
        $d.Reseau = @(Find-ImprimantesReseau 700)
        foreach ($ip in $d.Reseau) {
            $c = New-Candidat 'ip' "Imprimante reseau $ip (port $Port)" 35 "ip:$ip"
            $ordre++; $c.Ordre = $ordre
            [void]$d.Candidats.Add($c)
        }
        if ($Afficher) {
            if ($d.Reseau.Count -gt 0) { Say ("      trouve : {0}" -f ($d.Reseau -join ', ')) 'Gray' }
            else { Say "      aucune" 'DarkGray' }
        }
    }

    # 5. Information : appareils USB sans pilote
    $d.SansPilote = @(Get-UsbSansPilote)
    if ($Afficher -and $d.SansPilote.Count -gt 0) {
        Say ""
        Say "  Appareils USB branches mais SANS PILOTE (Windows ne sait pas s'en servir) :" 'Yellow'
        foreach ($u in $d.SansPilote) {
            $vid = Get-VidUsb ([string]$u.PNPDeviceID)
            $fab = Get-NomFabricant $vid
            $t = "     - {0}   (identifiant USB {1})" -f (ConvertTo-Ascii ([string]$u.Name)), $vid
            if ($fab) { $t += " - $fab" }
            Say $t 'Yellow'
        }
    }
    return $d
}

# ---------------------------------------------------------------------
# Envoi des octets a la cible enregistree
# ---------------------------------------------------------------------
# ---------------------------------------------------------------------
# v3.7 (23/12/2026) - Port serie : port libre, ou garde toute la journee par le
# logiciel de caisse. Dans ce cas on imprime par la connexion que la caisse a
# deja ouverte (voir RapidePort plus haut) : elle n'est ni fermee ni reglee.
# ---------------------------------------------------------------------
$Script:DernierEnvoi = $null
$Script:EtiquettesFaites = -1
$Script:ImagesAFinir = @{}
$Script:EtatImprimante = ''      # '' | papier | capot : dit par l'imprimante avant l'envoi
$Script:MotsEtat = @{ papier = 'plus de papier'; capot = 'capot ouvert' }

# Resultat d'un envoi sur un port COM -> $true / $false + message clair.
function Complete-EnvoiCom([string]$Nom, [int]$Baud, $r) {
    $Script:DernierEnvoi = $r
    $Script:EtiquettesFaites = $r.Faites
    $par = ''
    if ($r.Partage) { $par = ' par la connexion de ' + (ConvertTo-Ascii $r.Programme) }
    if ($r.Statut -eq 'ok') {
        Write-Journal ("{0}{1} : {2} etiquette(s), {3} octets en {4:0.0} s" -f $Nom, $par, $r.Faites, $r.Octets, ($r.MsTotal / 1000.0))
        return $true
    }
    # L'image commencee doit etre terminee, sinon l'imprimante prendrait le debut du
    # prochain ticket de caisse pour la suite de l'image (voir Complete-Images).
    Add-ImageAFinir $Nom $Baud $r.Reste
    if ($r.Etat) { $Script:EtatImprimante = $r.Etat; $Script:DerniereErreur = "$Nom : " + $Script:MotsEtat[$r.Etat] }
    elseif ($r.Promis) { $Script:DerniereErreur = "$Nom : l'imprimante attend (papier fini ou capot ouvert ?). L'etiquette commencee sortira toute seule des qu'elle sera prete" }
    elseif ($r.Statut -eq 'occupe') { $Script:DerniereErreur = "$Nom : la caisse imprime sans arret, reessayez dans un instant" }
    elseif ($r.Statut -eq 'attente' -or $r.Statut -eq 'bloque') { $Script:DerniereErreur = "$Nom : l'imprimante ne prend plus les donnees (papier fini, capot ouvert ou imprimante eteinte ?)" }
    else { $Script:DerniereErreur = "$Nom : " + (ConvertTo-Ascii $r.Raison) }
    Write-Journal ($Script:DerniereErreur + $par + " [" + $r.Statut + ", " + (ConvertTo-Ascii $r.Raison) + ", " + $r.Faites + "/" + $r.Etiquettes + " etiquette(s) sorties]")
    return $false
}

# Port COM. Garde par la caisse : on imprime par sa connexion ; si ce n'est pas
# possible, on attend qu'elle rende le port ($AttenteSec secondes au plus).
function Send-Com([string]$Nom, [int]$Baud, [byte[]]$Octets, [int]$AttenteSec = 20) {
    if (-not $Script:PortsOk) { return (Send-ComSimple $Nom $Baud $Octets $AttenteSec) }
    # Une etiquette coupee attend encore sa fin : d'abord elle, sinon l'imprimante melangerait les deux.
    $Script:ProchaineFinImage = (Get-Date); Complete-Images
    if ($Script:ImagesAFinir.ContainsKey($Nom)) {
        $Script:EtiquettesFaites = 0
        $Script:DerniereErreur = "$Nom : l'imprimante ne prend plus les donnees (papier fini, capot ouvert ou imprimante eteinte ?)"
        Write-Journal ($Script:DerniereErreur + " [une etiquette commencee attend sa fin]")
        return $false
    }
    $debut = Get-Date
    $limite = $debut.AddSeconds($AttenteSec)
    $signale = $false
    while ($true) {
        $r = [RapidePort]::Direct($Nom, $Baud, $Octets)
        if ($r.Statut -ne 'garde') {
            if ($signale) { Write-Journal ("{0} libere apres {1} s" -f $Nom, [int]((Get-Date) - $debut).TotalSeconds) }
            return (Complete-EnvoiCom $Nom $Baud $r)
        }
        $p = [RapidePort]::Partager($Nom, $Octets)
        if ($p.Statut -ne 'libre' -and $p.Statut -ne 'introuvable' -and $p.Statut -ne 'refuse') {
            return (Complete-EnvoiCom $Nom $Baud $p)
        }
        if (-not $signale) {
            $signale = $true
            Write-Journal ("{0} garde par un autre programme, sa connexion n'est pas utilisable ({1} ; programmes proteges : {2}) : attente jusqu'a {3} s" -f $Nom, (ConvertTo-Ascii $p.Raison), (ConvertTo-Ascii $p.Refuses), $AttenteSec)
            if ($p.Statut -ne 'libre') { Say ("     {0} occupe (la caisse imprime ?) : attente..." -f $Nom) 'DarkYellow' }
        }
        if ((Get-Date) -ge $limite) {
            $Script:PortsOccupes[$Nom] = $true
            $Script:PortInutilisable = $true
            $Script:EtiquettesFaites = 0
            if ($p.Statut -eq 'refuse' -and -not (Test-Admin)) {
                $Script:DerniereErreur = "$Nom est garde par le logiciel de caisse, et Windows ne nous laisse pas passer par lui : relancez RAPIDE-Imprimante.bat et repondez Oui"
            } else {
                $Script:DerniereErreur = "$Nom reste occupe par un autre programme (logiciel de caisse ?) apres $AttenteSec s"
            }
            Write-Journal $Script:DerniereErreur
            return $false
        }
        # Elle vient de fermer son port : peut-etre pour le rouvrir, on lui laisse 3 s.
        if ($p.Raison -match 'vient de fermer') { Start-Sleep -Seconds 3 } else { Start-Sleep -Milliseconds 300 }
    }
}

# Une etiquette coupee au milieu (plus de papier...) : des que l'imprimante est
# prete, on termine son image en blanc. Appele par la boucle, toutes les 3 s.
$Script:ProchaineFinImage = (Get-Date)
function Add-ImageAFinir([string]$Nom, [int]$Baud, $Reste) {
    if ($Reste -and $Reste.Length -gt 0) { $Script:ImagesAFinir[$Nom] = [pscustomobject]@{ Octets = [byte[]]$Reste; Baud = $Baud; Depuis = (Get-Date) } }
}

function Complete-Images {
    # Etiquettes restees en file (papier fini) : comment ont-elles fini ?
    if ($Script:PortsOk) {
        $a = [RapidePort]::Attendue()
        if ($a) {
            Write-Journal ("{0} : fin de l'attente de l'imprimante - {1} {2}, {3}/{4} etiquette(s) sorties" -f $a.Port, $a.Statut, (ConvertTo-Ascii $a.Raison), $a.Faites, $a.Etiquettes)
            Add-ImageAFinir $a.Port $a.Bauds $a.Reste
            # La caisse vient de fermer son port : on lui laisse 10 s pour le rouvrir avant de s'en servir.
            if ($a.Reste.Length -gt 0) { $Script:ProchaineFinImage = (Get-Date).AddSeconds(10) }
        }
    }
    if ($Script:ImagesAFinir.Count -eq 0 -or (Get-Date) -lt $Script:ProchaineFinImage) { return }
    foreach ($nom in @($Script:ImagesAFinir.Keys)) {
        $x = $Script:ImagesAFinir[$nom]
        $fini = $false
        if (((Get-Date) - $x.Depuis).TotalMinutes -gt 15) { $fini = $true }
        else {
            $r = [RapidePort]::Finir($nom, $x.Baud, $x.Octets)
            if ($r.Statut -eq 'ok') { $fini = $true; Write-Journal ("{0} : etiquette interrompue terminee ({1} octets), l'imprimante est prete" -f $nom, $x.Octets.Length) }
            elseif ($r.Octets -gt 0 -and $r.Octets -lt $x.Octets.Length) { $x.Octets = [byte[]]$x.Octets[$r.Octets..($x.Octets.Length - 1)] }
        }
        if ($fini) { $Script:ImagesAFinir.Remove($nom) }
    }
    $Script:ProchaineFinImage = (Get-Date).AddSeconds(3)
}

# Secours si RapidePort n'a pas pu etre charge : si le port est occupe, on
# reessaie toutes les 300 ms pendant $AttenteSec secondes.
function Send-ComSimple([string]$Nom, [int]$Baud, [byte[]]$Octets, [int]$AttenteSec = 20) {
    $debut = Get-Date
    $limite = $debut.AddSeconds($AttenteSec)
    $signale = $false
    $msTransfert = [int]([double]$Octets.Length * 10000.0 / [double]$Baud) + 5000
    while ($true) {
        $sp = New-PortSerie $Nom $Baud
        $sp.WriteTimeout = $msTransfert
        try {
            $sp.Open()
        } catch {
            $err = $_
            try { $sp.Dispose() } catch {}
            if (Test-AccesRefuse $err) {
                if ((Get-Date) -lt $limite) {
                    if (-not $signale) {
                        $signale = $true
                        Write-Journal ("{0} occupe par un autre programme (logiciel de caisse ?) : attente jusqu'a {1} s" -f $Nom, $AttenteSec)
                        Say ("     {0} occupe (la caisse imprime ?) : attente..." -f $Nom) 'DarkYellow'
                    }
                    Start-Sleep -Milliseconds 300
                    continue
                }
                $Script:PortsOccupes[$Nom] = $true
                $Script:PortInutilisable = $true
                $Script:DerniereErreur = "$Nom reste occupe par un autre programme (logiciel de caisse ?) apres $AttenteSec s"
            } else {
                $Script:DerniereErreur = "$Nom : " + (Get-Raison $err)
            }
            Write-Journal $Script:DerniereErreur
            return $false
        }
        try {
            if ($signale) { Write-Journal ("{0} libere apres {1} s" -f $Nom, [int]((Get-Date) - $debut).TotalSeconds) }
            $sp.Write($Octets, 0, $Octets.Length)
            $fin = (Get-Date).AddMilliseconds($msTransfert)
            while ($sp.BytesToWrite -gt 0 -and (Get-Date) -lt $fin) { Start-Sleep -Milliseconds 50 }
            Start-Sleep -Milliseconds 300
            return $true
        } catch {
            $Script:DerniereErreur = "$Nom : " + (Get-Raison $_)
            Write-Journal $Script:DerniereErreur
            return $false
        } finally {
            try { $sp.Close() } catch {}
            try { $sp.Dispose() } catch {}
        }
    }
}

function Send-File([string]$Nom, [byte[]]$Octets, [int]$Essais = 3) {
    for ($i = 1; $i -le $Essais; $i++) {
        $ok = $false
        $msg = ''
        try { $ok = [RapideRawPrinter]::SendBytes($Nom, $Octets) } catch { $msg = Get-Raison $_ }
        if ($ok) {
            if ($i -gt 1) { Write-Journal ("file '{0}' : reussi au essai {1}" -f $Nom, $i) }
            return $true
        }
        if (-not $msg) { $msg = Get-MessageWin32 ([RapideRawPrinter]::LastError) }
        $Script:DerniereErreur = "file Windows '" + (ConvertTo-Ascii $Nom) + "' : " + $msg
        if ($i -eq 1 -and $Essais -gt 1) { Write-Journal ($Script:DerniereErreur + ' - nouvel essai') }
        if ($i -lt $Essais) { Start-Sleep -Milliseconds 1000 }
    }
    Write-Journal $Script:DerniereErreur
    return $false
}

# v3.7 : par petits morceaux, et JAMAIS deux fois la meme etiquette. (Avant, une
# imprimante lente ou sans papier depassait 15 s et tout repartait du debut :
# 50 etiquettes demandees, 67 sorties.)
function Send-Ip([string]$Hote, [int]$P, [byte[]]$Octets) {
    $limite = (Get-Date).AddSeconds(12)
    while ($true) {
        $c = New-Object System.Net.Sockets.TcpClient
        $parti = 0
        $relie = $false
        try {
            $ar = $c.BeginConnect($Hote, $P, $null, $null)
            if (-not $ar.AsyncWaitHandle.WaitOne(3000)) { throw "pas de reponse de ${Hote} port $P" }
            $c.EndConnect($ar)
            $relie = $true
            $c.SendBufferSize = 8192
            $st = $c.GetStream()
            $st.WriteTimeout = 25000
            while ($parti -lt $Octets.Length) {
                $n = [Math]::Min(2048, $Octets.Length - $parti)
                $st.Write($Octets, $parti, $n)
                $parti += $n
            }
            $st.Flush()
            Start-Sleep -Milliseconds 200
            return $true
        } catch {
            if ($relie) {
                $Script:DerniereErreur = "reseau ${Hote}:${P} : l'imprimante ne prend plus les donnees (papier fini, capot ouvert ou imprimante eteinte ?)"
                Write-Journal ($Script:DerniereErreur + " [" + (Get-Raison $_) + ", " + $parti + "/" + $Octets.Length + " octets partis]")
                return $false
            }
            $Script:DerniereErreur = "reseau ${Hote}:${P} : " + (Get-Raison $_)
        } finally {
            try { $c.Close() } catch {}
        }
        if ((Get-Date) -ge $limite) { break }
        Start-Sleep -Milliseconds 700
    }
    Write-Journal $Script:DerniereErreur
    return $false
}

# Cible :
#   "COM3@9600" / "COM3"   imprimante sur port serie / USB virtuel
#   "ip:192.168.1.50[:p]"  imprimante reseau (port 9100 par defaut)
#   autre                  nom d'une file d'impression Windows (mode RAW)
function Send-Octets([string]$cible, [byte[]]$octets, [int]$AttenteCom = 20) {
    $Script:DerniereErreur = ''
    $Script:EtiquettesFaites = -1
    $Script:DernierEnvoi = $null
    $Script:PortInutilisable = $false
    $Script:EtatImprimante = ''
    try {
        if ($cible -match '^(COM\d+)(@(\d+))?$') {
            $nom = $Matches[1]
            $baud = 9600
            if ($Matches[3]) { $baud = [int]$Matches[3] }
            return (Send-Com $nom $baud $octets $AttenteCom)
        }
        if ($cible -match '^ip:(.+)$') {
            $h = $Matches[1]
            $p = $Port
            if ($h -match '^(.+):(\d+)$') { $h = $Matches[1]; $p = [int]$Matches[2] }
            return (Send-Ip $h $p $octets)
        }
        return (Send-File $cible $octets 3)
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        Write-Journal ("Erreur d'envoi : " + $Script:DerniereErreur)
        return $false
    }
}

# Une etiquette de l'application. Port COM qui reste inutilisable (garde par la caisse,
# partage impossible) : l'imprimante est-elle aussi sur le reseau ? Rend l'imprimante
# a utiliser ensuite ; le resultat est dans $Script:Envoye.
$Script:Envoye = $false
function Send-Etiquette([string]$Imprimante, [byte[]]$Octets) {
    $Script:Envoye = Send-Octets $Imprimante $Octets 20
    if (-not $Script:Envoye -and $Script:PortInutilisable -and (Get-Date) -ge $Script:ProchaineRechercheReseau) {
        $Script:ProchaineRechercheReseau = (Get-Date).AddMinutes(10)
        $erreurCom = $Script:DerniereErreur
        $nReseau = Find-ThermiqueReseau $false
        if ($nReseau) {
            Write-Journal ("Envoi sur " + $Imprimante + " en echec (" + $erreurCom + ") : route reseau " + $nReseau + " utilisee et enregistree")
            $Imprimante = "ip:$nReseau"
            Save-Config $Imprimante
            $Script:Envoye = Send-Octets $Imprimante $Octets 20
        } else {
            $Script:DerniereErreur = $erreurCom
        }
    }
    return $Imprimante
}

function Get-LibelleCible([string]$c) {
    if (-not $c) { return 'aucune' }
    if ($c -match '^(COM\d+)@(\d+)$') { return ("port {0} a {1} bauds" -f $Matches[1], $Matches[2]) }
    if ($c -match '^(COM\d+)$') { return ("port {0} a 9600 bauds" -f $Matches[1]) }
    if ($c -match '^ip:(.+)$') { return ("imprimante reseau " + $Matches[1]) }
    return ("file Windows '" + (ConvertTo-Ascii $c) + "'")
}

# ---------------------------------------------------------------------
# Configuration enregistree
# ---------------------------------------------------------------------
function Read-ConfigDe([string]$Fichier) {
    try {
        if (Test-Path $Fichier) {
            $v = [string](Get-Content $Fichier -Raw -ErrorAction Stop)
            $v = $v.Trim().TrimStart([char]0xFEFF).Trim()
            if ($v -and $v -notlike 'pont:*') { return $v }      # 'pont:' = port virtuel de la v3.6, retire
        }
    } catch {}
    return ''
}

function Read-Config { return (Read-ConfigDe $cfgFile) }

function Save-Config([string]$Valeur) {
    Set-Content -Path $cfgFile -Value $Valeur -Encoding UTF8
    Write-Journal ("Imprimante enregistree : " + $Valeur)
}

# Port COM enregistre qui ne repond pas (rien de branche ?) alors qu'un AUTRE
# port COM est garde par un programme (le logiciel de caisse) : c'est presque
# toujours le mauvais port. Renvoie la liste des ports occupes, sinon @().
function Get-ComSuspect([string]$c) {
    if ($c -notmatch '^(COM\d+)') { return @() }
    $nom = $Matches[1]
    $p = Find-BaudCom $nom
    if ($p.Etat -ne 'muet') { return @() }
    $occ = @()
    foreach ($sp in @(Get-PortsSerie)) {
        if ($sp.Port -eq $nom) { continue }
        if ($sp.Nom -match $Script:RegexComAutre) { continue }
        if ((Find-BaudCom $sp.Port).Etat -eq 'occupe') { $occ += $sp.Port }
    }
    return $occ
}

function Test-CiblePresente([string]$c) {
    if ($c -match '^(COM\d+)') {
        $n = $Matches[1]
        $noms = @()
        try { $noms = @([System.IO.Ports.SerialPort]::GetPortNames() | ForEach-Object { ([string]$_).Trim([char]0).Trim() }) } catch {}
        return ($noms -contains $n)
    }
    if ($c -like 'ip:*') { return $true }
    return (@(Get-FilesImpression | ForEach-Object { $_.Name }) -contains $c)
}

# ---------------------------------------------------------------------
# Pare-feu Windows
# ---------------------------------------------------------------------
function Set-RegleParefeu {
    $ErrorActionPreference = 'Continue'
    $nom = $Script:NomRegle
    $null = & netsh advfirewall firewall delete rule name="$nom" 2>&1
    $sortie = & netsh advfirewall firewall add rule name="$nom" dir=in action=allow protocol=TCP localport=$Port profile=any remoteip=localsubnet 2>&1
    $ok = ($LASTEXITCODE -eq 0)
    if (-not $ok) { Write-Journal ("netsh : " + (($sortie | ForEach-Object { [string]$_ }) -join ' ')) }
    return $ok
}

function Test-RegleParefeu {
    $ErrorActionPreference = 'Continue'
    $nom = $Script:NomRegle
    $null = & netsh advfirewall firewall show rule name="$nom" 2>&1
    return ($LASTEXITCODE -eq 0)
}

# Si quelqu'un a clique "Annuler" sur la fenetre du pare-feu, Windows a cree
# des regles qui BLOQUENT powershell.exe ; elles passent avant notre regle.
function Get-BlocagesPowershell {
    $r = @()
    try {
        foreach ($regle in @(Get-NetFirewallRule -Direction Inbound -Action Block -Enabled True -ErrorAction Stop)) {
            $app = $null
            try { $app = Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $regle -ErrorAction Stop } catch {}
            if ($app -and ([string]$app.Program) -match '(?i)\\powershell\.exe$') { $r += $regle }
        }
    } catch {}
    return $r
}

function Disable-BlocagesPowershell {
    $n = 0
    foreach ($regle in @(Get-BlocagesPowershell)) {
        try { Disable-NetFirewallRule -InputObject $regle -ErrorAction Stop; $n++ } catch {}
    }
    return $n
}

function Get-ProprietairePort {
    try {
        $c = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop)
        if ($c.Count -gt 0) {
            $p = Get-Process -Id $c[0].OwningProcess -ErrorAction Stop
            return [string]$p.ProcessName
        }
    } catch {}
    return ''
}

# ---------------------------------------------------------------------
# Essais automatiques
# ---------------------------------------------------------------------
# Attend que le travail quitte la file Windows. Renvoie '' s'il est parti
# (imprime), sinon son etat (il est alors supprime de la file).
function Wait-TravailImprime([string]$File, [int]$JobId, [int]$DelaiSec = 6) {
    if ($JobId -le 0) { return '' }
    if (-not (Get-Command Get-PrintJob -ErrorAction SilentlyContinue)) { return '' }
    $fin = (Get-Date).AddSeconds($DelaiSec)
    $statut = ''
    do {
        $j = $null
        try { $j = Get-PrintJob -PrinterName $File -ID $JobId -ErrorAction Stop } catch { return '' }
        if (-not $j) { return '' }
        $statut = [string]$j.JobStatus
        if ($statut -match '(?i)Printed|Complete') { return '' }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $fin)
    try { Remove-PrintJob -PrinterName $File -ID $JobId -ErrorAction Stop } catch {}
    if (-not $statut) { $statut = 'en attente' }
    return (ConvertTo-Ascii $statut)
}

function Invoke-EssaiFile([string]$NomFile, [int]$Numero) {
    $t = [byte[]](Get-TicketEssai $Numero ("file Windows " + $NomFile))
    if (-not (Send-File $NomFile $t 2)) { return $Script:DerniereErreur }
    $bloque = Wait-TravailImprime $NomFile ([RapideRawPrinter]::LastJobId) 6
    if ($bloque) {
        return ("le ticket reste bloque dans la file Windows (etat : $bloque) - imprimante hors ligne ou file reliee au mauvais port")
    }
    return ''
}

# Renvoie un objet : Statut 'confirme' | 'envoye' | 'echec', Cible, Raison,
# FileCreee (file creee pour l'essai, a supprimer si rien ne sort).
function Invoke-Essai($Cand, [int]$Numero, [bool]$EstAdmin) {
    $res = [pscustomobject]@{ Statut = 'echec'; Cible = $Cand.Cible; Raison = ''; FileCreee = '' }
    try {
        if ($Cand.Type -eq 'file') {
            $e = Invoke-EssaiFile $Cand.Cible $Numero
            if ($e) { $res.Raison = $e; return $res }
            $res.Statut = 'envoye'
            return $res
        }
        if ($Cand.Type -eq 'usbport') {
            if (-not $EstAdmin) { $res.Raison = 'droits administrateur necessaires pour creer la file (relancez et acceptez la demande de Windows)'; return $res }
            $avant = @(Get-FilesImpression | ForEach-Object { $_.Name }) -contains $Script:NomFileCreee
            $nom = New-FileThermique $Cand.Port
            if (-not $avant) { $res.FileCreee = $nom }
            $res.Cible = $nom
            $e = Invoke-EssaiFile $nom $Numero
            if ($e) { $res.Raison = $e; return $res }
            $res.Statut = 'envoye'
            return $res
        }
        if ($Cand.Type -eq 'com') {
            $nom = $Cand.Port
            $baud = $Cand.Baud
            $confirme = $Cand.Confirme
            if ($baud -eq 0) {
                # Le port etait occupe pendant la recherche : on attend 8 s qu'il
                # se libere, puis on cherche sa vitesse.
                $limite = (Get-Date).AddSeconds(8)
                $p = $null
                do {
                    $p = Find-BaudCom $nom
                    if ($p.Etat -ne 'occupe') { break }
                    Start-Sleep -Milliseconds 300
                } while ((Get-Date) -lt $limite)
                if ($p.Etat -eq 'occupe') {
                    $Script:PortsOccupes[$nom] = $true
                    $res.Raison = "$nom toujours garde ouvert par un autre programme (logiciel de caisse ?)"
                    return $res
                }
                if ($p.Etat -eq 'repond') { $baud = $p.Baud; $confirme = $true }
                elseif ($p.Etat -eq 'muet') { $baud = 9600 }
                else { $res.Raison = "$nom : " + $p.Raison; return $res }
            }
            $cible = "$nom@$baud"
            $res.Cible = $cible
            $t = [byte[]](Get-TicketEssai $Numero ("$nom a $baud bauds"))
            if (-not (Send-Octets $cible $t 8)) { $res.Raison = $Script:DerniereErreur; return $res }
            if ($confirme) { $res.Statut = 'confirme' } else { $res.Statut = 'envoye' }
            return $res
        }
        if ($Cand.Type -eq 'ip') {
            $t = [byte[]](Get-TicketEssai $Numero ("reseau " + $Cand.Cible.Substring(3)))
            if (-not (Send-Octets $Cand.Cible $t 0)) { $res.Raison = $Script:DerniereErreur; return $res }
            $res.Statut = 'envoye'
            return $res
        }
        $res.Raison = 'type inconnu'
    } catch {
        $res.Raison = Get-Raison $_
    }
    return $res
}

function Read-OuiNon([string]$Question) {
    $r = Read-Host $Question
    if ($null -eq $r) { return $true }
    $r = $r.Trim()
    return ($r -eq '' -or $r -match '^[oOyY]')
}

# Question "un ticket est-il sorti ?" : la reponse par defaut est NON.
# Avant, Entree valait Oui : un port COM vide (rien de branche) etait
# enregistre comme "l'imprimante" et la caisse ne recevait jamais rien.
function Read-OuiNonStrict([string]$Question) {
    $r = Read-Host $Question
    if ($null -eq $r) { return $false }
    return ($r.Trim() -match '^[oOyY]')
}

function Remove-FileCreee([string]$Nom) {
    if (-not $Nom) { return }
    try { Remove-Printer -Name $Nom -ErrorAction Stop; Write-Journal "File '$Nom' supprimee (rien n'est sorti)" } catch {}
}

# Essaie les candidats dans l'ordre. Renvoie le gagnant ou $null.
# $Script:Essais garde la liste de tout ce qui a ete essaye.
function Invoke-Essais($d, [bool]$EstAdmin) {
    $Script:Essais = New-Object System.Collections.ArrayList
    $Script:NonEssayes = 0
    $liste = @($d.Candidats | Where-Object { $_.Score -gt 0 } |
        Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Ordre'; Ascending = $true })
    if ($liste.Count -gt $Script:MaxEssais) { $Script:NonEssayes = $liste.Count - $Script:MaxEssais }
    $n = 0
    foreach ($c in $liste) {
        if ($n -ge $Script:MaxEssais) { break }
        $n++
        Say ""
        Say ("  Essai {0} : {1}" -f $n, $c.Libelle) 'Cyan'
        $r = Invoke-Essai $c $n $EstAdmin
        $trace = [pscustomobject]@{ Numero = $n; Libelle = $c.Libelle; Resultat = '' }
        [void]$Script:Essais.Add($trace)
        if ($r.Statut -eq 'echec') {
            $trace.Resultat = 'echec : ' + $r.Raison
            Say ("     -> impossible : " + $r.Raison) 'Red'
            Write-Journal ("Essai {0} ({1}) : echec - {2}" -f $n, $c.Libelle, $r.Raison)
            Remove-FileCreee $r.FileCreee
            continue
        }
        if ($r.Statut -eq 'confirme') {
            $trace.Resultat = 'OK (l''imprimante a repondu)'
            Say "     -> l'imprimante a repondu : c'est elle." 'Green'
            Write-Journal ("Essai {0} ({1}) : confirme par l'imprimante" -f $n, $c.Libelle)
            return $r
        }
        Start-Sleep -Milliseconds 1500
        $oui = Read-OuiNonStrict ("  Un ticket 'TEST {0}' est-il VRAIMENT sorti ? Tapez O pour oui [o/N]" -f $n)
        if ($oui) {
            $trace.Resultat = 'OK (ticket sorti)'
            Write-Journal ("Essai {0} ({1}) : ticket sorti" -f $n, $c.Libelle)
            return $r
        }
        $trace.Resultat = 'envoye, mais aucun ticket'
        Write-Journal ("Essai {0} ({1}) : envoye, aucun ticket" -f $n, $c.Libelle)
        Remove-FileCreee $r.FileCreee
    }
    return $null
}

# ---------------------------------------------------------------------
# Mode partage : la caisse imprime via la passerelle
# ---------------------------------------------------------------------
function Test-ImprimantePartage {
    try { return [bool](Get-Printer -Name $Script:NomPartage -ErrorAction Stop) } catch { return $false }
}

# Cree le port TCP 127.0.0.1:9100 (RAW, sans SNMP) et l'imprimante Windows
# "RAPIDE Partage" avec le pilote Generic / Text Only. Droits administrateur.
function New-ImprimantePartage {
    if (Test-ImprimantePartage) { return $true }
    try {
        $existe = $false
        try { $existe = [bool](Get-PrinterPort -Name $Script:PortPartage -ErrorAction Stop) } catch {}
        if (-not $existe) {
            Add-PrinterPort -Name $Script:PortPartage -PrinterHostAddress '127.0.0.1' -PortNumber $Port -ErrorAction Stop
        }
        # SNMP coupe : sans agent SNMP sur 127.0.0.1, Windows croirait l'imprimante "hors ligne".
        try {
            $cle = 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Monitors\Standard TCP/IP Port\Ports\' + $Script:PortPartage
            if (Test-Path $cle) { Set-ItemProperty -Path $cle -Name 'SNMP Enabled' -Value 0 -Type DWord -ErrorAction Stop }
        } catch { Write-Journal ("Partage : SNMP non modifie - " + (Get-Raison $_)) }
        if (-not (Install-PiloteTexte)) {
            # Sans pilote texte : la caisse peut quand meme imprimer via la passerelle si
            # elle accepte une imprimante reseau (127.0.0.1, port 9100) - voir le message.
            throw "pilote Windows 'Generic / Text Only' absent de ce PC : dans le logiciel de caisse, choisissez une imprimante RESEAU / TCP-IP, adresse 127.0.0.1, port 9100"
        }
        Add-Printer -Name $Script:NomPartage -DriverName 'Generic / Text Only' -PortName $Script:PortPartage -ErrorAction Stop
        try { Set-Printer -Name $Script:NomPartage -Comment 'Passerelle RAPIDE HACCP : transmet les tickets a l''imprimante de la caisse' -ErrorAction SilentlyContinue } catch {}
        try { Restart-Service -Name Spooler -Force -ErrorAction Stop; Start-Sleep -Seconds 2 } catch { Write-Journal ("Partage : spouleur non redemarre - " + (Get-Raison $_)) }
        Write-Journal ("Partage : imprimante '" + $Script:NomPartage + "' creee sur " + $Script:PortPartage)
        return $true
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        Write-Journal ("Partage : echec - " + $Script:DerniereErreur)
        return $false
    }
}

# En mode partage la passerelle DOIT tourner : raccourci de demarrage automatique.
function New-RaccourciDemarrage {
    try {
        $dossier = [Environment]::GetFolderPath('Startup')
        $lnk = Join-Path $dossier 'RAPIDE HACCP - Imprimante.lnk'
        $ws = New-Object -ComObject WScript.Shell
        $s = $ws.CreateShortcut($lnk)
        $s.TargetPath = 'powershell.exe'
        $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "' + $PSCommandPath + '" -Auto'
        $s.WorkingDirectory = Split-Path $PSCommandPath -Parent
        $s.Description = 'Passerelle d''impression RAPIDE HACCP'
        $s.Save()
        Write-Journal ("Demarrage automatique : " + $lnk)
        return $true
    } catch {
        Write-Journal ("Demarrage automatique : echec - " + (Get-Raison $_))
        return $false
    }
}

function Show-ModeEmploiPartage([string[]]$PortsOccupes) {
    Say ""
    Say "  =====================================================" 'Cyan'
    Say "   Mode partage : la caisse imprime via la passerelle" 'Cyan'
    Say "  =====================================================" 'Cyan'
    Say ("  L'imprimante Windows '" + $Script:NomPartage + "' existe maintenant sur ce PC.") 'White'
    Say "  Dans le LOGICIEL DE CAISSE (reglages > imprimante tickets), choisissez :" 'White'
    Say ("   - l'imprimante Windows '" + $Script:NomPartage + "'") 'Green'
    Say "   - ou, s'il propose 'imprimante reseau / TCP-IP' : adresse 127.0.0.1, port 9100" 'Green'
    if ($PortsOccupes -and $PortsOccupes.Count -gt 0) {
        Say ("   (a la place du port " + ($PortsOccupes -join ', ') + " qu'il utilisait)") 'Gray'
    }
    Say "  Puis redemarrez le logiciel de caisse : il ne garde plus le port pour lui." 'White'
    Say "  La passerelle recevra ses tickets et les enverra a l'imprimante, avec les etiquettes." 'White'
    Say "  Elle demarre avec Windows : laissez-la tourner (fenetre reduite)." 'Yellow'
}

# Attend qu'un port COM se libere (la caisse a ete reconfiguree et redemarree).
function Wait-PortLibre([string]$Nom, [int]$MaxSec = 600) {
    $fin = (Get-Date).AddSeconds($MaxSec)
    $i = 0
    while ((Get-Date) -lt $fin) {
        $sp = $null
        try {
            $sp = New-PortSerie $Nom 9600
            $sp.Open(); $sp.Close()
            return $true
        } catch {
            if (-not (Test-AccesRefuse $_)) { return $true }   # autre erreur : ce n'est plus "occupe"
        } finally { try { if ($sp) { $sp.Dispose() } } catch {} }
        if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true); if ($k.Key -eq 'Escape') { return $false } }
        $i++
        if ($i % 6 -eq 0) { Say ("     ... " + $Nom + " toujours occupe (Echap pour arreter d'attendre)") 'DarkGray' }
        Start-Sleep -Seconds 5
    }
    return $false
}

# Propose le mode partage quand un port est garde par la caisse (ou que rien
# n'a marche). Rend $true si une nouvelle recherche doit etre lancee.
function Invoke-ProposerPartage($d, [bool]$EstAdmin) {
    $occupes = @($Script:PortsOccupes.Keys)
    Say ""
    Say "  -----------------------------------------------------" 'Cyan'
    Say "   Solution sans changer de materiel : le mode partage" 'Cyan'
    Say "  -----------------------------------------------------" 'Cyan'
    Say "  On cree une imprimante Windows 'RAPIDE Partage' qui pointe vers cette passerelle." 'White'
    Say "  Le logiciel de caisse imprime dessus ; la passerelle transmet tout a la vraie" 'White'
    Say "  imprimante, tickets de caisse ET etiquettes, l'un apres l'autre. Plus de port bloque." 'White'
    if (-not $EstAdmin) {
        Say "  (il faut l'autorisation de Windows : relancez ce programme et repondez Oui)" 'Yellow'
        return $false
    }
    Say "  ATTENTION - dernier recours : il faudra changer un reglage du logiciel de caisse." 'Yellow'
    Say "  Certaines caisses se bloquent ou n'ouvrent plus le tiroir avec cette imprimante." 'Yellow'
    Say "  Si la caisse n'imprime plus comme avant : remettez son ANCIEN reglage d'imprimante." 'Yellow'
    Say "  Plus sur : brancher la prise RESEAU de l'imprimante sur la box, puis relancer." 'Green'
    if (-not (Read-OuiNonStrict "  Creer l'imprimante 'RAPIDE Partage' quand meme ? Tapez O pour oui [o/N]")) { return $false }
    if (-not (New-ImprimantePartage)) {
        Say ("  Impossible de creer l'imprimante : " + $Script:DerniereErreur) 'Red'
        return $false
    }
    Say ("  Imprimante '" + $Script:NomPartage + "' creee.") 'Green'
    if (New-RaccourciDemarrage) { Say "  La passerelle demarrera avec Windows (dossier Demarrage)." 'Green' }
    Show-ModeEmploiPartage $occupes
    Say ""
    if ($occupes.Count -gt 0) {
        $p = $occupes[0]
        Say ("  Quand c'est fait, j'attends que " + $p + " se libere (10 min max, Echap pour passer)...") 'Yellow'
        if (Wait-PortLibre $p 600) {
            Say ("  " + $p + " est libre : nouvelle recherche.") 'Green'
            Write-Journal ("Partage : " + $p + " libere, nouvelle recherche")
            $Script:PortsOccupes = @{}
            return $true
        }
        Say ("  " + $p + " est toujours occupe. Reconfigurez la caisse, puis relancez ce programme.") 'Yellow'
        return $false
    }
    Read-Host "  Reconfigurez la caisse, puis appuyez sur Entree pour chercher a nouveau" | Out-Null
    return $true
}

# ---------------------------------------------------------------------
# Reglage TOUT AUTOMATIQUE (par defaut depuis le 08/11/2026) : aucune question.
# On ne retient QU'UNE imprimante a tickets reconnue :
#  1. port COM qui repond au signal d'etat ESC/POS (DLE EOT) ;
#  2. file Windows dont le nom ou le pilote est celui d'une imprimante a
#     tickets (HP, Canon, Brother, Epson jet d'encre... sont ecartees) ;
#  3. imprimante USB sans pilote : file 'Generic / Text Only' creee.
# Jamais un port COM muet au hasard, jamais une imprimante reseau de bureau.
# Port COM garde par le logiciel de caisse : 'RAPIDE Partage' est cree tout
# seul ; il ne reste qu'UNE consigne (la choisir dans le logiciel de caisse).
# ---------------------------------------------------------------------
# ---------------------------------------------------------------------
# 09/11/2026 - AL MADINAH : imprimante a tickets branchee en serie (COM1, la
# caisse) ET en Ethernet, mais restee sur son adresse d'USINE (192.168.123.100)
# alors que la boutique est en 192.168.1.x : injoignable. La passerelle donne au
# PC une 2e adresse dans ce reseau (192.168.123.250, jamais utilisee comme
# source pour Internet), verifie que c'est bien une imprimante a tickets
# (signal d'etat ESC/POS) et l'utilise : la caisse garde COM1, rien a changer.
# ---------------------------------------------------------------------
$Script:AdressesUsine = @('192.168.123.100', '192.168.192.168')

# $Reelle = $true (v3.4) : ecarte une AUTRE passerelle RAPIDE (un 2e PC de
# caisse) qui repond aussi au signal d'etat. La passerelle ferme la connexion
# juste apres sa reponse ; une vraie imprimante la garde ouverte. Sans cela,
# deux PC de caisse pourraient se renvoyer les etiquettes l'un a l'autre.
function Test-EscPosIp([string]$Ip, [int]$P = 9100, [bool]$Reelle = $false) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Ip, $P, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1500)) { return $false }
        $c.EndConnect($ar)
        $s = $c.GetStream()
        $s.ReadTimeout = 1500
        $s.Write([byte[]](0x10, 0x04, 0x01), 0, 3); $s.Flush()
        $b = $s.ReadByte()
        if (-not ($b -ge 0 -and (($b -band 0x93) -eq 0x12))) { return $false }
        if (-not $Reelle) { return $true }
        Start-Sleep -Milliseconds 300
        try {
            $s.ReadTimeout = 800
            $s.Write([byte[]](0x10, 0x04, 0x04), 0, 3); $s.Flush()
            $b2 = $s.ReadByte()
            return ($b2 -ge 0)          # -1 = connexion fermee : c'est une passerelle
        } catch {
            # Delai depasse = connexion toujours ouverte (imprimante qui ne connait
            # pas ce 2e signal) : vraie imprimante. Autre erreur = connexion coupee.
            $ex = $_.Exception
            while ($ex.InnerException) { $ex = $ex.InnerException }
            if ($ex -is [System.Net.Sockets.SocketException]) {
                return ($ex.SocketErrorCode -eq [System.Net.Sockets.SocketError]::TimedOut)
            }
            return $false
        }
    } catch {
        return $false
    } finally {
        try { $c.Close() } catch {}
    }
}

function Test-Port9100([string]$Ip) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Ip, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1500)) { return $false }
        $c.EndConnect($ar)
        return [bool]$c.Connected
    } catch {
        return $false
    } finally {
        try { $c.Close() } catch {}
    }
}

# v3.4 - Rend 'etat' (signal d'etat ESC/POS recu), 'port' (le port 9100 repond
# mais sans signal d'etat : certaines cartes reseau d'imprimante ne le renvoient
# pas) ou ''. A une adresse d'USINE d'imprimante a tickets, sur un reseau a part,
# un port 9100 ouvert est forcement l'imprimante a tickets.
function Test-AdresseUsine([string]$Ip) {
    for ($i = 0; $i -lt 2; $i++) {
        if (Test-EscPosIp $Ip) { return 'etat' }
        Start-Sleep -Milliseconds 400
    }
    if (Test-Port9100 $Ip) { return 'port' }
    return ''
}

# v3.7 (23/12/2026) - Donner une adresse fixe a une carte reseau en DHCP COUPE le
# DHCP : le PC de caisse perdrait son adresse et Internet (vu sur un vrai Windows).
# Windows 10 (1703) et plus savent garder les deux, a condition de le demander.
# L'adresse n'est gardee apres un redemarrage que si l'imprimante y repond.
function Add-AdresseEnPlus([int]$Carte, [string]$Adresse) {
    $avant = @(Get-NetIPAddress -InterfaceIndex $Carte -AddressFamily IPv4 -ErrorAction Stop | ForEach-Object { $_.IPAddress })
    $dhcp = ([string](Get-NetIPInterface -InterfaceIndex $Carte -AddressFamily IPv4 -ErrorAction Stop).Dhcp -eq 'Enabled')
    if ($dhcp) {
        if ([Environment]::OSVersion.Version.Build -lt 15063) { throw 'carte en DHCP, ce Windows ne sait pas ajouter une 2e adresse sans couper le reseau' }
        Invoke-Netsh @('interface', 'ipv4', 'set', 'interface', [string]$Carte, 'dhcpstaticipcoexistence=enabled')
    }
    Invoke-Netsh @('interface', 'ipv4', 'add', 'address', [string]$Carte, $Adresse, '255.255.255.0', 'skipassource=true', 'store=active')
    Start-Sleep -Milliseconds 500
    $apres = @(Get-NetIPAddress -InterfaceIndex $Carte -AddressFamily IPv4 -ErrorAction Stop | ForEach-Object { $_.IPAddress })
    if (@($avant | Where-Object { $apres -notcontains $_ }).Count -gt 0) {
        # Ne devrait jamais arriver : on remet la carte comme avant.
        try { Invoke-Netsh @('interface', 'ipv4', 'delete', 'address', [string]$Carte, $Adresse) } catch {}
        if ($dhcp) { try { Set-NetIPInterface -InterfaceIndex $Carte -AddressFamily IPv4 -Dhcp Enabled -ErrorAction Stop; $null = & ipconfig /renew 2>&1 } catch {} }
        throw "l'adresse du PC a change : reglage annule"
    }
}

function Save-AdresseEnPlus([int]$Carte, [string]$Adresse) {
    try {
        Invoke-Netsh @('interface', 'ipv4', 'delete', 'address', [string]$Carte, $Adresse)
        Invoke-Netsh @('interface', 'ipv4', 'add', 'address', [string]$Carte, $Adresse, '255.255.255.0', 'skipassource=true', 'store=persistent')
    } catch {
        Write-Journal ("Adresse $Adresse gardee jusqu'au redemarrage seulement : " + (Get-Raison $_))
        try { Invoke-Netsh @('interface', 'ipv4', 'add', 'address', [string]$Carte, $Adresse, '255.255.255.0', 'skipassource=true', 'store=active') } catch {}
    }
    Start-Sleep -Milliseconds 1500
}

function Invoke-Netsh([string[]]$Mots) {
    $ErrorActionPreference = 'Continue'
    $o = & netsh @Mots 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('netsh : ' + (ConvertTo-Ascii ((@($o) | ForEach-Object { [string]$_ }) -join ' '))) }
}

function Find-ImprimanteUsine([bool]$EstAdmin) {
    $locaux = @(Get-ReseauxLocaux | Where-Object { (Get-ScoreIp $_) -gt -50 })
    $bases = @($locaux | ForEach-Object { (($_.Ip -split '\.')[0..2]) -join '.' })
    foreach ($ip in $Script:AdressesUsine) {
        $base = (($ip -split '\.')[0..2]) -join '.'
        if ($bases -contains $base) {
            # deja joignable (reseau de la boutique, ou adresse .250 ajoutee avant)
            $t0 = Test-AdresseUsine $ip
            $parAlias = (@($locaux | ForEach-Object { $_.Ip }) -contains "$base.250")
            if ($t0 -eq 'etat' -or ($t0 -eq 'port' -and $parAlias)) {
                Write-Journal ("Imprimante a tickets a son adresse d'usine $ip (reponse : $t0)")
                return $ip
            }
            Write-Journal ("Adresse d'usine $ip : pas d'imprimante a tickets (reponse : '$t0')")
            continue
        }
        if (-not $EstAdmin) { continue }
        # Carte reseau principale (celle qui a une passerelle et qui est connectee).
        $carte = $null
        try {
            $carte = Get-NetIPConfiguration -ErrorAction Stop |
                Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
        } catch {}
        if (-not $carte) { continue }
        $alias = "$base.250"
        $ajoutee = $false
        try {
            Add-AdresseEnPlus $carte.InterfaceIndex $alias
            $ajoutee = $true
            Start-Sleep -Seconds 3
        } catch {
            Write-Journal ("Adresse d'usine : ajout de $alias impossible - " + (Get-Raison $_))
            continue
        }
        Say ("    - imprimante a l'adresse d'usine $ip ?") 'Gray'
        $t1 = Test-AdresseUsine $ip
        if ($t1) {
            Save-AdresseEnPlus $carte.InterfaceIndex $alias
            Write-Journal ("Imprimante a tickets trouvee a son adresse d'usine $ip (le PC a recu l'adresse $alias ; reponse : $t1)")
            return $ip
        }
        Write-Journal ("Adresse d'usine $ip : aucune reponse (cable reseau de l'imprimante branche sur la box / le switch ?)")
        if ($ajoutee) {
            try { Remove-NetIPAddress -InterfaceIndex $carte.InterfaceIndex -IPAddress $alias -Confirm:$false -ErrorAction Stop } catch {}
        }
    }
    return $null
}

# ---------------------------------------------------------------------
# v3.4 (10/11/2026) - REGLE : on ne derange JAMAIS le logiciel de caisse.
# Chaque commerce a sa caisse et son imprimante : la seule route qui marche
# partout sans rien changer a la caisse est la prise RESEAU de l'imprimante.
# Elle est donc cherchee EN PREMIER (meme reseau, puis adresse d'usine),
# avant les ports COM. Rend l'adresse IP, ou $null.
# ---------------------------------------------------------------------
# ---------------------------------------------------------------------
# v3.5 (14/11/2026) - L'imprimante est joignable seulement a son adresse d'usine
# (autre reseau que la boutique) : l'iPad / l'iPhone ne peuvent pas l'atteindre
# directement. On lui donne une adresse LIBRE du reseau de la boutique avec la
# commande des imprimantes Xprinter et compatibles (1F 1B 1F 91 00 49 50 + IP).
# Si l'imprimante n'accepte pas la commande, rien ne change : la passerelle
# continue par l'adresse d'usine. Jamais en mode -Auto (question posee).
# ---------------------------------------------------------------------
function Move-ImprimanteVersBoutique([string]$Ip) {
    $pc = @(Get-AdressesPc | Where-Object { $_ -notmatch '\.250$' }) | Select-Object -First 1
    if (-not $pc) { return $null }
    $base = (($pc -split '\.')[0..2]) -join '.'
    if ($Ip -like "$base.*") { return $null }
    $nouvelle = $null
    foreach ($h in 240..201) {
        $c = "$base.$h"
        $repond = $false
        try { $repond = [bool](Test-Connection -ComputerName $c -Count 1 -Quiet -ErrorAction SilentlyContinue) } catch {}
        if (-not $repond -and -not (Test-Port9100 $c)) { $nouvelle = $c; break }
    }
    if (-not $nouvelle) { return $null }
    Say ""
    Say ("  L'imprimante est a son adresse d'usine ($Ip), hors du reseau de la boutique ($base.x).") 'Yellow'
    Say ("  Je peux lui donner l'adresse $nouvelle : l'iPad / l'iPhone imprimeront alors directement,") 'White'
    Say  "  meme si ce PC est eteint. Le logiciel de caisse n'est pas touche." 'White'
    if (-not (Read-OuiNonStrict ("  Donner a l'imprimante l'adresse $nouvelle ? Tapez O pour oui [o/N]"))) { return $null }
    $octets = [byte[]](0x1F, 0x1B, 0x1F, 0x91, 0x00, 0x49, 0x50) + [byte[]]($nouvelle -split '\.' | ForEach-Object { [byte]$_ })
    if (-not (Send-Ip $Ip $Port $octets)) { Write-Journal ("Changement d'adresse : envoi impossible - " + $Script:DerniereErreur); return $null }
    Say "  Commande envoyee : l'imprimante redemarre (bip). Attente (1 minute maxi)..." 'Gray'
    $fin = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $fin) {
        Start-Sleep -Seconds 3
        if ((Test-EscPosIp $nouvelle) -or (Test-Port9100 $nouvelle)) {
            Say ("  Reussi : l'imprimante repond a $nouvelle") 'Green'
            Write-Journal ("Imprimante deplacee de $Ip vers $nouvelle (reseau de la boutique)")
            return $nouvelle
        }
    }
    Say "  L'imprimante n'a pas pris la nouvelle adresse : on continue par l'adresse d'usine." 'Yellow'
    Write-Journal ("Changement d'adresse vers $nouvelle sans effet (imprimante non compatible ?) : on garde $Ip")
    return $null
}

function Find-ThermiqueReseau([bool]$EstAdmin, $Ips = $null, [string]$Preferee = '') {
    if ($null -eq $Ips) { $Ips = @(Find-ImprimantesReseau 700) }
    $bons = @()
    foreach ($ip in @($Ips)) {
        $ok = Test-EscPosIp ([string]$ip) $Port $true
        if (-not $ok) { Start-Sleep -Milliseconds 400; $ok = Test-EscPosIp ([string]$ip) $Port $true }
        if ($ok) { $bons += [string]$ip }
    }
    if ($bons.Count -gt 1) { Write-Journal ("Plusieurs imprimantes a tickets en reseau : " + ($bons -join ', ')) }
    if ($Preferee -and ($bons -contains $Preferee)) { return $Preferee }
    if ($bons.Count -gt 0) { return $bons[0] }
    $u = Find-ImprimanteUsine $EstAdmin
    if ($u) { return $u }
    return $null
}

# La caisse a-t-elle imprime a travers 'RAPIDE Partage' ces 7 derniers jours ?
# (un ticket arrive alors a la passerelle depuis 127.0.0.1)
function Test-PartageUtilise {
    try {
        $limite = (Get-Date).AddDays(-7)
        foreach ($f in @($logFile, ($logFile + '.1'))) {
            if (-not (Test-Path $f)) { continue }
            foreach ($l in @(Get-Content -Path $f -ErrorAction Stop | Where-Object { $_ -match 'imprimee \(.*depuis 127\.0\.0\.1\)' })) {
                if ($l -match '^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})') {
                    $quand = [datetime]::MinValue
                    if ([datetime]::TryParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$quand)) {
                        if ($quand -gt $limite) { return $true }
                    }
                }
            }
        }
    } catch { return $true }    # dans le doute : on considere qu'elle sert
    return $false
}

# Route reseau trouvee : 'RAPIDE Partage' ne sert plus a rien. On ne l'enleve
# QUE si la caisse ne s'en sert pas (sinon elle ne pourrait plus imprimer).
function Remove-PartageInutile([bool]$EstAdmin) {
    if (-not (Test-ImprimantePartage)) { return }
    if (Test-PartageUtilise) {
        Say ("     ('" + $Script:NomPartage + "' est conservee : la caisse s'en est servie recemment)") 'Gray'
        Write-Journal "Partage : imprimante conservee (utilisee ces 7 derniers jours)"
        return
    }
    if (-not $EstAdmin) { return }
    try {
        Remove-Printer -Name $Script:NomPartage -ErrorAction Stop
        try { Remove-PrinterPort -Name $Script:PortPartage -ErrorAction Stop } catch {}
        Say ("     ('" + $Script:NomPartage + "' n'est plus utile : enlevee de Windows)") 'Gray'
        Write-Journal "Partage : imprimante inutile enlevee (route reseau trouvee)"
    } catch {
        Write-Journal ("Partage : non enlevee - " + (Get-Raison $_))
    }
}

# La caisse garde le port COM et l'imprimante n'est pas joignable par le
# reseau : on n'y touche pas, on explique la solution qui ne change rien a la caisse.
function Show-ConseilCaisse([string[]]$Ports) {
    Say ""
    Say "  =====================================================" 'Cyan'
    Say ("   Le logiciel de caisse garde l'imprimante (" + ($Ports -join ', ') + ")") 'Cyan'
    Say "  =====================================================" 'Cyan'
    Say "  On ne touche PAS au logiciel de caisse : il continue d'imprimer comme avant." 'Green'
    Say "  Pour imprimer AUSSI les etiquettes sur cette imprimante :" 'White'
    Say "   1. Regardez l'arriere de l'imprimante a tickets. S'il y a une prise RESEAU" 'White'
    Say "      (Ethernet, comme celle de la box), reliez-la a la box ou au switch" 'White'
    Say "      avec un cable reseau. Laissez le cable de la caisse en place." 'White'
    Say "   2. Relancez RAPIDE-Imprimante.bat : l'imprimante est trouvee toute seule." 'White'
    Say "  Pas de prise reseau ? S'il y a une prise USB libre sur l'imprimante, reliez-la" 'Gray'
    Say "  au PC avec un cable USB (en plus du cable de la caisse), puis relancez." 'Gray'
    Say "  Sinon : une petite imprimante RESEAU (Wi-Fi ou Ethernet) pour les etiquettes," 'Gray'
    Say "  environ 50 a 100 EUR. La caisse garde la sienne." 'Gray'
    Say "  Besoin d'aide : Diagnostic-Imprimante.bat (meme dossier) envoie un rapport au support." 'DarkGray'
}

$Script:DossierMachine = Join-Path $env:ProgramData 'RapideHACCP'
$Script:DossierProg    = Join-Path $Script:DossierMachine 'passerelle'

# =====================================================================
# v3.7 (23/12/2026) - LA PASSERELLE TOURNE TOUTE SEULE, sans fenetre.
# Avant, il fallait laisser une fenetre noire ouverte : fermee par erreur, ou
# figee par un clic dedans, plus rien ne s'imprimait. Le programme est copie dans
# %ProgramData%\RapideHACCP\passerelle (modifiable par un administrateur
# seulement) et une tache Windows le lance a l'ouverture de la session, puis le
# relance dans les 5 minutes s'il s'arrete. Desinstaller-Imprimante.bat enleve tout.
# =====================================================================
$Script:NomTacheFond = 'RAPIDE HACCP - Imprimante'
$Script:DossierReglages = Join-Path $Script:DossierMachine 'reglages'
$Script:FichiersProgramme = @('RAPIDE-Imprimante.ps1', 'RAPIDE-Imprimante.bat', 'Desinstaller-Imprimante.bat', 'Diagnostic-Imprimante.bat', 'Diagnostic-Imprimante.ps1', 'LISEZ-MOI.txt')

function Test-TacheFond {
    try { return [bool](Get-ScheduledTask -TaskName $Script:NomTacheFond -ErrorAction Stop) } catch { return $false }
}

# Version de la passerelle qui repond sur ce PC ('' = aucune).
function Get-VersionActive {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect('127.0.0.1', $Script:PortWeb, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1500)) { return '' }
        $c.EndConnect($ar)
        $s = $c.GetStream()
        $s.ReadTimeout = 4000
        $q = [System.Text.Encoding]::ASCII.GetBytes("GET /status HTTP/1.1`r`nHost: 127.0.0.1`r`nConnection: close`r`n`r`n")
        $s.Write($q, 0, $q.Length)
        $lecteur = New-Object System.IO.StreamReader($s)
        if ($lecteur.ReadToEnd() -match '"version"\s*:\s*"([^"]+)"') { return $Matches[1] }
    } catch {} finally { try { $c.Close() } catch {} }
    return ''
}

# Les raccourcis des anciennes versions relanceraient l'ancien programme a chaque demarrage.
function Remove-AnciensRaccourcis {
    $dossiers = @([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup'))
    # Relance en administrateur avec un autre compte : le dossier de la personne connectee.
    try { $dossiers += (Join-Path (Split-Path $Script:CfgUtilisateur -Parent) 'Microsoft\Windows\Start Menu\Programs\Startup') } catch {}
    foreach ($d in @($dossiers | Where-Object { $_ } | Sort-Object -Unique)) {
        if (-not (Test-Path $d)) { continue }
        foreach ($l in @(Get-ChildItem -Path $d -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
            try {
                $s = (New-Object -ComObject WScript.Shell).CreateShortcut($l.FullName)
                if (([string]$s.Arguments + ' ' + [string]$s.TargetPath) -match 'RAPIDE-Imprimante\.(ps1|bat)') {
                    Remove-Item -Path $l.FullName -Force -ErrorAction Stop
                    Write-Journal ("Ancien demarrage automatique enleve : " + $l.FullName)
                }
            } catch { Write-Journal ("Ancien demarrage automatique non enleve : " + $l.FullName + " - " + (Get-Raison $_)) }
        }
    }
}

# Seuls Windows et les administrateurs peuvent modifier ce dossier.
function Protect-Dossier([string]$Dossier) {
    if (-not (Test-Path $Dossier)) { New-Item -ItemType Directory -Path $Dossier -Force | Out-Null }
    $ErrorActionPreference = 'Continue'
    $null = & icacls $Dossier /setowner '*S-1-5-32-544' /T /C /Q 2>&1
    $null = & icacls $Dossier /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' /C /Q 2>&1
    if ($LASTEXITCODE -ne 0) { return $false }
    $null = & icacls (Join-Path $Dossier '*') /reset /T /C /Q 2>&1
    return $true
}

# Arrete les passerelles deja en marche (anciennes versions comprises), sauf celle-ci
# et le programme qui l'a lancee. Rend le nombre de programmes arretes.
function Stop-ProcessusPasserelles {
    $garder = @($PID)
    try { $garder += [int](Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction Stop).ParentProcessId } catch {}
    $n = 0
    try {
        foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction Stop)) {
            if ($garder -contains [int]$p.ProcessId) { continue }
            if (([string]$p.CommandLine) -notmatch 'RAPIDE-Imprimante\.ps1' -or ([string]$p.CommandLine) -match '-ConfigOnly|-Desinstaller') { continue }
            try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; $n++ } catch { Write-Journal ("Ancienne passerelle non arretee : " + (Get-Raison $_)) }
        }
    } catch {}
    if ($n -gt 0) { Write-Journal ("$n ancienne(s) passerelle(s) arretee(s)"); Start-Sleep -Milliseconds 800 }
    return $n
}

function Stop-AnciennesPasserelles {
    try { Stop-ScheduledTask -TaskName $Script:NomTacheFond -ErrorAction Stop } catch {}
    return (Stop-ProcessusPasserelles)
}

function Install-Fond([string]$Cible) {
    try {
        foreach ($d in @($Script:DossierMachine, $Script:DossierProg, $Script:DossierReglages)) {
            if (-not (Protect-Dossier $d)) { throw "le dossier $d n'a pas pu etre protege" }
        }
        $src = Split-Path $PSCommandPath -Parent
        if ($src -ne $Script:DossierProg) {
            foreach ($f in $Script:FichiersProgramme) {
                $p = Join-Path $src $f
                if (Test-Path $p) { Copy-Item -Path $p -Destination $Script:DossierProg -Force; try { Unblock-File -Path (Join-Path $Script:DossierProg $f) -ErrorAction Stop } catch {} }
            }
        }
        $ps1 = Join-Path $Script:DossierProg 'RAPIDE-Imprimante.ps1'
        if (-not (Test-Path $ps1)) { throw "copie du programme impossible" }
        Set-Content -Path (Join-Path $Script:DossierReglages 'imprimante.txt') -Value $Cible -Encoding UTF8
        $arg = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $ps1 + '" -Auto -ConfigDir "' + $Script:DossierReglages + '"'
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg -WorkingDirectory $Script:DossierProg
        $t1 = New-ScheduledTaskTrigger -AtLogOn
        $t2 = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(2)) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)
        $pr = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Highest
        $st = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -Priority 5
        Register-ScheduledTask -TaskName $Script:NomTacheFond -Action $action -Trigger @($t1, $t2) -Principal $pr -Settings $st -Description 'Etiquettes RAPIDE HACCP sur l''imprimante de la caisse' -Force -ErrorAction Stop | Out-Null
        Remove-AnciensRaccourcis
        [void](Stop-AnciennesPasserelles)
        Start-ScheduledTask -TaskName $Script:NomTacheFond -ErrorAction Stop
        $fin = (Get-Date).AddSeconds(60)
        while ((Get-Date) -lt $fin) {
            Start-Sleep -Seconds 1
            if ((Get-VersionActive) -eq $Script:Version) {
                Write-Journal ("Passerelle installee : tache '" + $Script:NomTacheFond + "', " + $ps1)
                return $true
            }
        }
        throw "la passerelle ne repond pas apres 60 s"
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        Write-Journal ("Installation en arriere-plan impossible : " + $Script:DerniereErreur)
        try { Unregister-ScheduledTask -TaskName $Script:NomTacheFond -Confirm:$false -ErrorAction Stop } catch {}
        return $false
    }
}

# Chrome et Edge demandent 'acceder aux appareils du reseau local ?' avant de laisser
# l'application web parler a cette passerelle ; un clic sur 'Bloquer' et plus rien ne
# sort. Reglage prevu par Google et Microsoft : l'autorisation est donnee d'avance aux
# SEULS sites RAPIDE HACCP (le menu de Chrome affiche alors 'gere par votre organisation').
$Script:SitesRapide = @('https://app.rapidehaccp.fr', 'https://rapidehaccp.fr')
$Script:ClesNavigateurs = @('HKLM:\SOFTWARE\Policies\Google\Chrome\LocalNetworkAccessAllowedForUrls', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\LocalNetworkAccessAllowedForUrls')
function Set-AutorisationNavigateurs([bool]$Donner = $true) {
    foreach ($cle in $Script:ClesNavigateurs) {
        try {
            if (-not (Test-Path $cle)) { if (-not $Donner) { continue }; New-Item -Path $cle -Force -ErrorAction Stop | Out-Null }
            $k = Get-Item -Path $cle -ErrorAction Stop
            $deja = @{}
            foreach ($n in @($k.GetValueNames())) { $deja[$n] = [string]$k.GetValue($n) }
            if ($Donner) {
                foreach ($s in $Script:SitesRapide) {
                    if ($deja.Values -contains $s) { continue }
                    $i = 1
                    while ($deja.ContainsKey([string]$i)) { $i++ }
                    New-ItemProperty -Path $cle -Name ([string]$i) -Value $s -PropertyType String -Force -ErrorAction Stop | Out-Null
                    $deja[[string]$i] = $s
                }
            } else {
                foreach ($n in @($deja.Keys)) { if ($Script:SitesRapide -contains $deja[$n]) { Remove-ItemProperty -Path $cle -Name $n -Force -ErrorAction Stop; $deja.Remove($n) } }
                if ($deja.Count -eq 0) { Remove-Item -Path $cle -Force -ErrorAction Stop }
            }
        } catch { Write-Journal ("Autorisation du navigateur (" + $cle + ") : " + (Get-Raison $_)) }
    }
}

# Desinstaller-Imprimante.bat : tout ce que ce programme a ajoute a Windows.
function Uninstall-Passerelle {
    try { Stop-ScheduledTask -TaskName $Script:NomTacheFond -ErrorAction Stop } catch {}
    try { Unregister-ScheduledTask -TaskName $Script:NomTacheFond -Confirm:$false -ErrorAction Stop } catch {}
    [void](Stop-AnciennesPasserelles)
    Remove-AnciensRaccourcis
    Set-AutorisationNavigateurs $false
    $ErrorActionPreference = 'Continue'
    $null = & netsh advfirewall firewall delete rule name="$($Script:NomRegle)" 2>&1
    try { Set-Location $env:TEMP } catch {}
    foreach ($d in @($Script:DossierProg, $Script:DossierReglages)) { try { if (Test-Path $d) { Remove-Item -Path $d -Recurse -Force -ErrorAction Stop } } catch { Write-Journal ("Dossier non supprime : " + $d + " - " + (Get-Raison $_)) } }
    Write-Journal "Passerelle desinstallee"
    return (-not (Test-TacheFond))
}

function Select-ThermiqueAuto($d, [bool]$EstAdmin) {
    $com = @($d.Candidats | Where-Object { $_.Type -eq 'com' -and $_.Confirme } | Sort-Object -Property Score -Descending)
    if ($com.Count -gt 0) {
        Say ("  -> imprimante a tickets : " + $com[0].Libelle) 'Green'
        Write-Journal ("Tout auto : " + $com[0].Libelle)
        return [pscustomobject]@{ Statut = 'confirme'; Cible = $com[0].Cible; Raison = ''; FileCreee = '' }
    }
    foreach ($f in @($d.Candidats | Where-Object { $_.Type -eq 'file' -and $_.Score -ge 55 } | Sort-Object -Property Score -Descending)) {
        $e = Invoke-EssaiFile $f.Cible 1
        if (-not $e) {
            Say ("  -> imprimante a tickets : " + $f.Libelle) 'Green'
            Write-Journal ("Tout auto : " + $f.Libelle)
            return [pscustomobject]@{ Statut = 'envoye'; Cible = $f.Cible; Raison = ''; FileCreee = '' }
        }
        Write-Journal ("Tout auto : " + $f.Libelle + " ecartee - " + $e)
    }
    if ($EstAdmin) {
        foreach ($u in @($d.Candidats | Where-Object { $_.Type -eq 'usbport' })) {
            $r = Invoke-Essai $u 1 $EstAdmin
            if ($r.Statut -ne 'echec') {
                Say ("  -> imprimante USB installee : " + $r.Cible) 'Green'
                Write-Journal ("Tout auto : file creee " + $r.Cible)
                return $r
            }
            Remove-FileCreee $r.FileCreee
        }
    }
    return $null
}

function Use-ThermiqueReseau([string]$n, [bool]$EstAdmin) {
    if ($Script:AdressesUsine -contains $n) {
        $dep = Move-ImprimanteVersBoutique $n      # v3.5
        if ($dep) { $n = $dep }
    }
    Say ("  -> imprimante a tickets en reseau : $n") 'Green'
    Say "     Le logiciel de caisse n'est pas touche : laissez-le sur son reglage habituel." 'Green'
    Write-Journal ("Tout auto : imprimante a tickets en reseau $n (la caisse garde son port)")
    Remove-PartageInutile $EstAdmin
    return [pscustomobject]@{ Statut = 'confirme'; Cible = "ip:$n"; Raison = ''; FileCreee = '' }
}

function Invoke-ToutAuto($d, [bool]$EstAdmin) {
    Say ""
    Say "  Reglage automatique : recherche de l'imprimante a tickets..." 'White'
    # v3.4 - 1. La prise reseau de l'imprimante d'abord : la caisse garde son
    #           port (COM, USB...) et n'est jamais derangee.
    $n = Find-ThermiqueReseau $false $d.Reseau
    if ($n) { return (Use-ThermiqueReseau $n $EstAdmin) }
    # 2. Port COM libre qui repond, file Windows a tickets, USB sans pilote.
    $r = Select-ThermiqueAuto $d $EstAdmin
    if ($r) { return $r }
    # 3. v3.7 : la caisse garde le port COM -> on imprime par sa connexion.
    $r = Select-PortCaisse $d $EstAdmin
    if ($r) { return $r }
    # 4. Imprimante Ethernet restee sur son adresse d'usine (il faut alors donner une
    #    2e adresse a ce PC : seulement si rien d'autre n'a marche).
    $n = Find-ThermiqueReseau $EstAdmin $d.Reseau
    if ($n) { return (Use-ThermiqueReseau $n $EstAdmin) }
    # 5. Pas possible : on ne cree PLUS 'RAPIDE Partage' tout seul (10/11/2026 : une
    #    caisse reglee dessus s'est bloquee). On explique.
    $occupes = @($Script:PortsOccupes.Keys)
    if ($occupes.Count -eq 0) { return $null }
    $Script:CaisseGardePort = $true
    Write-Journal ("Tout auto : " + ($occupes -join ', ') + " garde par la caisse, pas de route reseau : caisse laissee telle quelle")
    Show-ConseilCaisse $occupes
    return $null
}

# ---------------------------------------------------------------------
# v3.7 - Reglage : chaque imprimante proposee est confirmee par UN ticket et UNE
# question. Rien n'est enregistre sur la seule foi d'un envoi sans erreur.
# ---------------------------------------------------------------------
# Question a laquelle il faut vraiment repondre (Entree seule ne compte pas).
function Read-OuiNonClair([string]$Question) {
    for ($i = 0; $i -lt 6; $i++) {
        $r = Read-Host $Question
        if ($null -eq $r) { return $false }
        if ($r.Trim() -match '^[oOyY]') { return $true }
        if ($r.Trim() -match '^[nN]') { return $false }
        Say "  Tapez O (oui) ou N (non), puis Entree." 'Yellow'
    }
    return $false
}

# Ticket 'Passerelle OK' sur cette imprimante, puis la question. $Ancienne : imprimante
# deja enregistree ; si elle ne repond plus, on en cherche une autre sans rien demander.
function Test-Sortie([string]$Cible, [string[]]$Ips, [bool]$Ancienne = $false) {
    for ($i = 0; $i -lt 3; $i++) {
        Say ("  Ticket de test sur : " + (Get-LibelleCible $Cible)) 'White'
        $t = [byte[]](Get-EtiquetteTest -Imprimante (Get-LibelleCible $Cible) -Adresses $Ips -Port $Port -Message 'Passerelle OK')
        if (Send-Octets $Cible $t 20) {
            if (Read-OuiNonClair "  Un ticket 'Passerelle OK' est-il sorti de l'imprimante ? [o/n]") {
                Write-Journal ("Ticket 'Passerelle OK' sorti : " + $Cible)
                return $true
            }
            Write-Journal ("Ticket 'Passerelle OK' envoye mais pas sorti : " + $Cible)
            return $false
        }
        Say ("     -> impossible : " + $Script:DerniereErreur) 'Red'
        if ($Ancienne -and $Script:DerniereErreur -notmatch 'papier|capot') { return $false }
        if ($i -lt 2 -and -not (Read-OuiNonClair "  Verifiez le papier, le capot et le cable. Reessayer cette imprimante ? [o/n]")) { return $false }
    }
    return $false
}

# Ports COM gardes par la caisse : on imprime par sa connexion, et on demande.
function Select-PortCaisse($d, [bool]$EstAdmin) {
    $n = 0
    foreach ($c in @($d.Candidats | Where-Object { $_.Type -eq 'com' -and $_.Partage } | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Ordre'; Ascending = $true })) {
        $n++
        Say ""
        Say ("  " + $c.Port + " est garde par le logiciel de caisse (" + $c.Programme + ").") 'Cyan'
        Say "  On imprime par sa connexion : la caisse n'est ni arretee, ni modifiee." 'Cyan'
        $r = Invoke-Essai $c $n $EstAdmin
        if ($r.Statut -eq 'echec') {
            Say ("     -> impossible : " + $r.Raison) 'Red'
            Write-Journal ("Partage de " + $c.Port + " : echec - " + $r.Raison)
            continue
        }
        if (Read-OuiNonClair ("  Un ticket 'TEST {0}' est-il sorti de l'imprimante ? [o/n]" -f $n)) {
            Write-Journal ("Partage de " + $c.Port + " avec " + $c.Programme + " : ticket sorti")
            $r | Add-Member -NotePropertyName Vu -NotePropertyValue $true -Force
            return $r
        }
        Write-Journal ("Partage de " + $c.Port + " avec " + $c.Programme + " : envoye, aucun ticket")
    }
    return $null
}

# Rend l'imprimante a utiliser ('' = aucune ne marche).
function Invoke-Reglage([string]$Actuelle, [bool]$EstAdmin, [string[]]$Ips) {
    if ($Actuelle) {
        Say ""
        if (Test-CiblePresente $Actuelle) {
            Say ("  Imprimante enregistree : " + (Get-LibelleCible $Actuelle)) 'Green'
            if (Test-Sortie $Actuelle $Ips $true) { return $Actuelle }
            Say "  On cherche une autre solution..." 'Yellow'
        } else {
            Say ("  L'imprimante enregistree (" + (Get-LibelleCible $Actuelle) + ") n'est plus detectee : nouvelle recherche.") 'Yellow'
        }
    }
    Say ""
    $dec = Get-Decouverte -EstAdmin $EstAdmin -AvecReseau $true -Afficher $true -SonderCom $true
    $nbC = @($dec.Candidats | Where-Object { $_.Score -gt 0 }).Count
    Write-Journal ("Recherche : {0} file(s), {1} port(s) COM, {2} USB sans file, {3} reseau, {4} candidat(s)" -f $dec.Files.Count, $dec.Com.Count, $dec.UsbLibres.Count, $dec.Reseau.Count, $nbC)
    Say ""
    $g = $null
    $guidee = $true
    if (-not $Manuel) {
        $g = Invoke-ToutAuto $dec $EstAdmin
        if ($g -and -not $g.Vu) {
            Say ""
            if ($g.Cible -eq $Actuelle -or -not (Test-Sortie $g.Cible $Ips)) { Write-Journal ("Tout auto : " + $g.Cible + " ecartee (aucun ticket)"); Remove-FileCreee $g.FileCreee; $g = Select-PortCaisse $dec $EstAdmin }
        }
        if (-not $g -and $Script:CaisseGardePort) {
            # La caisse garde le port et sa connexion ne marche pas : conseils deja affiches, le support est prevenu.
            if (Send-RapportSupport (Get-RapportCourt $dec) '') { Say "  (Un rapport technique - materiel seulement - a ete envoye au support RAPIDE HACCP.)" 'DarkGray' }
            Say ""
            $guidee = Read-OuiNonStrict "  Essayer quand meme les autres solutions (questions, mode partage) ? Tapez O pour oui [o/N]"
        } elseif (-not $g) { Say ""; Say "  Reglage automatique impossible : recherche guidee (quelques questions)." 'Yellow' }
    }
    if (-not $g -and $guidee) {
        Say ""
        Say "  On imprime des petits tickets 'TEST 1', 'TEST 2'... jusqu'a trouver le bon chemin." 'White'
        $g = Invoke-Essais $dec $EstAdmin
        $tours = 0
        while (-not $g -and $tours -lt 2) {
            $tours++
            Show-Bilan $dec $EstAdmin
            if (-not (Invoke-ProposerPartage $dec $EstAdmin)) { break }
            Say ""
            $dec = Get-Decouverte -EstAdmin $EstAdmin -AvecReseau $false -Afficher $true -SonderCom $true
            Say ""
            $g = Invoke-Essais $dec $EstAdmin
        }
        if (-not $g) {
            Say ""
            $ipm = Read-Host "  Imprimante reseau sur un autre reseau ? Tapez son adresse IP (sinon Entree)"
            if ($ipm) { $ipm = $ipm.Trim() }
            if ($ipm -match '^\d{1,3}(\.\d{1,3}){3}(:\d+)?$' -and (Test-Sortie "ip:$ipm" $Ips)) { return "ip:$ipm" }
        }
        if (-not $g) {
            Say ""
            if (Read-OuiNon "  Envoyer un rapport au support RAPIDE HACCP pour qu'il trouve la cause ? [O/n]") {
                $commerce = Read-Host "  Nom de votre commerce (facultatif)"
                if (Send-RapportSupport (Get-RapportCourt $dec) $commerce) { Say "  Rapport envoye. Merci ! Le support vous repondra avec la solution." 'Green' }
                else { Say ("  Envoi impossible (" + $Script:DerniereErreur + "). Lancez Diagnostic-Imprimante.bat.") 'Yellow' }
            }
        }
    }
    if (-not $g) { return '' }
    Say ""
    Say ("  Imprimante trouvee : " + (Get-LibelleCible $g.Cible)) 'Green'
    return [string]$g.Cible
}

function Show-Fin([string[]]$Ips) {
    Say ""
    Say "  =====================================================" 'Green'
    Say "   C'EST PRET" 'Green'
    Say "  =====================================================" 'Green'
    Say "  Sur ce PC      : app.rapidehaccp.fr > Etiquettes > Imprimer" 'White'
    Say "                   (rechargez la page si elle etait deja ouverte)" 'Gray'
    Say "  iPhone / iPad  : Reglages > Imprimante thermique >" 'White'
    Say "                   Trouver et regler automatiquement" 'White'
    if ($Ips -and $Ips.Count -gt 0) { Say ("                   (adresse de ce PC : {0}, port {1})" -f $Ips[0], $Port) 'Gray' }
    Say ""
    Say "  La passerelle tourne maintenant toute seule et demarre avec Windows." 'White'
    Say "  Vous pouvez fermer cette fenetre." 'White'
    Say "  Pour tout enlever un jour : Desinstaller-Imprimante.bat" 'DarkGray'
}

function Show-Bilan($d, [bool]$EstAdmin) {
    Say ""
    Say "  =====================================================" 'DarkYellow'
    Say "   Aucune imprimante n'a fonctionne. Resume :" 'Yellow'
    Say "  =====================================================" 'DarkYellow'
    if ($Script:Essais -and $Script:Essais.Count -gt 0) {
        foreach ($e in $Script:Essais) { Say ("   TEST {0} - {1}" -f $e.Numero, $e.Libelle) 'White'; Say ("            {0}" -f $e.Resultat) 'Gray' }
    } else {
        Say "   Rien a essayer : Windows ne voit aucune imprimante utilisable." 'White'
    }
    if ($Script:NonEssayes -gt 0) { Say ("   ({0} autre(s) possibilite(s) non essayee(s))" -f $Script:NonEssayes) 'DarkGray' }
    Say ""
    Say "  Cause probable et solution :" 'Yellow'
    $rien = $true
    foreach ($p in @($Script:PortsOccupes.Keys)) {
        $rien = $false
        Say ("  * Le port {0} est garde ouvert par un autre programme, tres probablement" -f $p) 'White'
        Say  "    le logiciel de caisse. Tant qu'il le garde, personne d'autre ne peut l'utiliser." 'White'
        Say  "    -> Le mieux : reliez la prise RESEAU (Ethernet) de l'imprimante a la box," 'Green'
        Say  "       puis relancez. Rien a changer dans la caisse." 'Green'
        Say  "    -> Sinon : installez le pilote Windows du fabricant, reglez la caisse sur cette" 'Green'
        Say ("       imprimante Windows (et non plus sur {0}), puis relancez ce programme." -f $p) 'Green'
    }
    if ($d.SansPilote.Count -gt 0) {
        $rien = $false
        Say "  * Un appareil USB n'a pas de pilote (liste en jaune plus haut)." 'White'
        Say "    -> Installez le pilote du fabricant (CD fourni ou site : Xprinter, Munbyn, Rongta," 'Green'
        Say "       HPRT, Epson, Star...), puis relancez ce programme." 'Green'
    }
    if ($d.UsbLibres.Count -gt 0 -and -not $EstAdmin) {
        $rien = $false
        Say "  * Une imprimante USB sans pilote a ete vue, mais il faut l'autorisation de Windows" 'White'
        Say "    pour l'installer. -> Relancez et repondez Oui a la demande de Windows." 'Green'
    }
    if ($rien) {
        Say "  * Le logiciel de caisse parle peut-etre a l'imprimante avec son propre pilote USB." 'White'
        Say "    -> Installez le pilote Windows du fabricant de l'imprimante (CD ou site du" 'Green'
        Say "       fabricant), reglez la caisse sur cette imprimante Windows, puis relancez." 'Green'
    }
    Say "  * Imprimante reseau (cable Ethernet) : allumez-la ; elle est trouvee toute seule si" 'White'
    Say "    elle est sur le meme reseau. Son adresse IP est sur son ticket d'auto-test" 'White'
    Say "    (bouton FEED maintenu en allumant l'imprimante)." 'White'
    Say ""
    Say "  Besoin d'aide ? Double-cliquez Diagnostic-Imprimante.bat et envoyez le fichier" 'DarkGray'
    Say "  du bureau a contact@rapidehaccp.fr" 'DarkGray'
}

# Mode -Auto sans configuration : meilleur candidat sans question.
function Find-CibleSilencieuse([bool]$EstAdmin) {
    $n = Find-ThermiqueReseau $EstAdmin
    if ($n) { return [pscustomobject]@{ Cible = "ip:$n"; Confirme = $true; Libelle = "imprimante a tickets en reseau $n" } }
    $d = Get-Decouverte -EstAdmin $EstAdmin -AvecReseau $false -Afficher $false -SonderCom $true
    $conf = @($d.Candidats | Where-Object { $_.Confirme } | Sort-Object -Property @{ Expression = 'Score'; Descending = $true })
    if ($conf.Count -gt 0) { return [pscustomobject]@{ Cible = $conf[0].Cible; Confirme = $true; Libelle = $conf[0].Libelle } }
    $files = @($d.Candidats | Where-Object { $_.Type -eq 'file' -and $_.Score -ge 55 } | Sort-Object -Property @{ Expression = 'Score'; Descending = $true })
    if ($files.Count -gt 0) { return [pscustomobject]@{ Cible = $files[0].Cible; Confirme = $false; Libelle = $files[0].Libelle } }
    return $null
}

# ---------------------------------------------------------------------
# Affichage de l'adresse IP en grand
# ---------------------------------------------------------------------
$Script:Police = @{
    '0' = @('###', '# #', '# #', '# #', '###'); '1' = @(' # ', '## ', ' # ', ' # ', '###')
    '2' = @('###', '  #', '###', '#  ', '###'); '3' = @('###', '  #', '###', '  #', '###')
    '4' = @('# #', '# #', '###', '  #', '  #'); '5' = @('###', '#  ', '###', '  #', '###')
    '6' = @('###', '#  ', '###', '# #', '###'); '7' = @('###', '  #', '  #', '  #', '  #')
    '8' = @('###', '# #', '###', '# #', '###'); '9' = @('###', '# #', '###', '  #', '###')
    '.' = @(' ', ' ', ' ', ' ', '#')
}

function Write-GrandTexte([string]$Texte, [string]$Couleur = 'Yellow') {
    for ($ligne = 0; $ligne -lt 5; $ligne++) {
        $s = '    '
        foreach ($ch in $Texte.ToCharArray()) {
            $k = [string]$ch
            if ($Script:Police.ContainsKey($k)) { $s += $Script:Police[$k][$ligne] + ' ' }
        }
        Write-Host $s -ForegroundColor $Couleur
    }
}

function Show-Adresses([string[]]$Ips) {
    Say ""
    Say "  Dans l'application RAPIDE HACCP : Reglages > Imprimante thermique" 'White'
    if (-not $Ips -or $Ips.Count -eq 0) {
        Say "   Aucune adresse IP detectee. Ce PC est-il connecte au reseau ?" 'Red'
        return
    }
    Say ("  Adresse a saisir (port {0}) :" -f $Port) 'White'
    Say ""
    Write-GrandTexte $Ips[0] 'Yellow'
    Say ""
    Say ("     {0}   port {1}" -f $Ips[0], $Port) 'Yellow'
    if ($Ips.Count -gt 1) {
        Say ("  Autres adresses de ce PC (si la premiere ne marche pas) : {0}" -f (($Ips[1..($Ips.Count - 1)]) -join ', ')) 'DarkGray'
    }
    Say "  L'iPad ou l'iPhone doit etre sur le meme reseau (Wi-Fi de la boutique)." 'DarkGray'
}

# ---------------------------------------------------------------------
# Ecoute du port 9100
# ---------------------------------------------------------------------
function Start-Ecoute {
    try {
        $l = New-Object System.Net.Sockets.TcpListener -ArgumentList ([System.Net.IPAddress]::Any), $Port
        $l.Start()
        return $l
    } catch {
        Write-Journal ("Impossible d'ouvrir le port $Port : " + (Get-Raison $_))
        return $null
    }
}

# ---------------------------------------------------------------------
# v3.0 (16/10/2026) : serveur web local pour l'application web
# ---------------------------------------------------------------------
# Un navigateur ne sait pas ouvrir une connexion brute sur le port 9100.
# L'application web (PC de caisse, https://app.rapidehaccp.fr) parle donc a
# cette passerelle en HTTP sur 127.0.0.1:9180 - uniquement depuis ce PC
# (adresse de bouclage) et uniquement depuis les sites RAPIDE HACCP :
#   GET  /status            passerelle presente ? imprimante reglee ?
#   POST /print             corps = octets ESC/POS -> imprimante reglee
#   GET  /scan              imprimantes reseau (port 9100) trouvees
#   POST /test?cible=...    ticket "TEST" sur une imprimante trouvee
#   POST /use?cible=...     enregistre cette imprimante
# Chrome / Edge demandent une fois l'autorisation "reseau local" : les
# en-tetes Access-Control-Allow-Private-Network la rendent possible.
$Script:PortWeb = 9180
$Script:OriginesWeb = @('https://app.rapidehaccp.fr', 'https://rapidehaccp.fr', 'http://localhost:5173', 'http://127.0.0.1:5173')
$Script:CorpsMaxWeb = 4MB
$Script:NumeroTestWeb = 0
$Script:PartageAvec = ''          # logiciel de caisse dont on utilise la connexion

function Start-EcouteWeb {
    try {
        $l = New-Object System.Net.Sockets.TcpListener -ArgumentList ([System.Net.IPAddress]::Loopback), $Script:PortWeb
        $l.Start()
        return $l
    } catch {
        Write-Journal ("Impossible d'ouvrir le port web $($Script:PortWeb) : " + (Get-Raison $_))
        return $null
    }
}

function ConvertTo-JsonWeb($Objet) {
    return (ConvertTo-Json -InputObject $Objet -Compress -Depth 4)
}

function Send-ReponseWeb($Flux, [int]$Code, [string]$Origine, [string]$Json) {
    $libelles = @{ 200 = 'OK'; 204 = 'No Content'; 400 = 'Bad Request'; 403 = 'Forbidden'; 404 = 'Not Found'; 413 = 'Payload Too Large'; 502 = 'Bad Gateway' }
    $corps = [System.Text.Encoding]::UTF8.GetBytes([string]$Json)
    $h = "HTTP/1.1 $Code " + $libelles[$Code] + "`r`n"
    if ($Origine) {
        $h += "Access-Control-Allow-Origin: $Origine`r`nVary: Origin`r`n"
        $h += "Access-Control-Allow-Methods: GET, POST, OPTIONS`r`nAccess-Control-Allow-Headers: Content-Type`r`n"
        $h += "Access-Control-Allow-Private-Network: true`r`nAccess-Control-Max-Age: 600`r`n"
    }
    $h += "Content-Type: application/json; charset=utf-8`r`nCache-Control: no-store`r`nConnection: close`r`n"
    $h += ("Content-Length: {0}`r`n`r`n" -f $corps.Length)
    $tete = [System.Text.Encoding]::ASCII.GetBytes($h)
    $Flux.Write($tete, 0, $tete.Length)
    if ($corps.Length -gt 0) { $Flux.Write($corps, 0, $corps.Length) }
    $Flux.Flush()
}

# Lit une requete HTTP/1.1 simple : ligne de requete, en-tetes, corps
# (Content-Length). Rend $null si la requete est illisible.
function Read-RequeteWeb($Flux) {
    $Flux.ReadTimeout = 5000
    $tampon = New-Object byte[] 16384
    $mem = New-Object System.IO.MemoryStream
    try {
        $finTete = -1
        $debut = 0
        while ($finTete -lt 0) {
            $n = 0
            try { $n = $Flux.Read($tampon, 0, $tampon.Length) } catch { return $null }
            if ($n -le 0) { return $null }
            $mem.Write($tampon, 0, $n)
            if ($mem.Length -gt 65536) { return $null }
            $tout = $mem.ToArray()
            for ($i = [Math]::Max(3, $debut); $i -lt $tout.Length; $i++) {
                if ($tout[$i - 3] -eq 13 -and $tout[$i - 2] -eq 10 -and $tout[$i - 1] -eq 13 -and $tout[$i] -eq 10) { $finTete = $i + 1; break }
            }
            $debut = [Math]::Max(3, $tout.Length - 3)
        }
        $tout = $mem.ToArray()
        $lignes = [System.Text.Encoding]::ASCII.GetString($tout, 0, $finTete) -split "`r`n"
        $premiere = $lignes[0] -split ' '
        if ($premiere.Count -lt 2) { return $null }
        $entetes = @{}
        foreach ($l in $lignes[1..($lignes.Count - 1)]) {
            $k = $l.IndexOf(':')
            if ($k -gt 0) { $entetes[$l.Substring(0, $k).Trim().ToLowerInvariant()] = $l.Substring($k + 1).Trim() }
        }
        $longueur = 0
        if ($entetes.ContainsKey('content-length')) { [void][int]::TryParse($entetes['content-length'], [ref]$longueur) }
        if ($longueur -gt $Script:CorpsMaxWeb) { return [pscustomobject]@{ Methode = $premiere[0]; Chemin = $premiere[1]; Entetes = $entetes; Corps = $null; TropGros = $true } }
        $corps = New-Object System.IO.MemoryStream
        $deja = $tout.Length - $finTete
        if ($deja -gt 0) { $corps.Write($tout, $finTete, [Math]::Min($deja, $longueur)) }
        while ($corps.Length -lt $longueur) {
            $n = 0
            try { $n = $Flux.Read($tampon, 0, [Math]::Min($tampon.Length, $longueur - $corps.Length)) } catch { break }
            if ($n -le 0) { break }
            $corps.Write($tampon, 0, $n)
        }
        return [pscustomobject]@{ Methode = $premiere[0].ToUpperInvariant(); Chemin = $premiere[1]; Entetes = $entetes; Corps = $corps.ToArray(); TropGros = $false }
    } finally {
        $mem.Dispose()
    }
}

function Get-ParametreWeb([string]$Chemin, [string]$Nom) {
    $q = $Chemin.IndexOf('?')
    if ($q -lt 0) { return '' }
    foreach ($paire in $Chemin.Substring($q + 1) -split '&') {
        $kv = $paire -split '=', 2
        if ($kv[0] -eq $Nom -and $kv.Count -eq 2) { return [System.Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
    }
    return ''
}

# Une cible proposee par la page doit etre une imprimante reseau, un port
# COM ou une file Windows existante - jamais une adresse hors du reseau local.
function Test-CibleWeb([string]$c) {
    if ($c -match '^ip:(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(:\d{2,5})?$') {
        $a = [int]$Matches[1]; $b = [int]$Matches[2]
        return ($a -eq 10 -or ($a -eq 192 -and $b -eq 168) -or ($a -eq 172 -and $b -ge 16 -and $b -le 31))
    }
    if ($c -match '^COM\d+(@\d+)?$') { return $true }
    if ($c -and $c -ne $Script:NomPartage) { return (@(Get-FilesImpression | ForEach-Object { $_.Name }) -contains $c) }
    return $false
}

function Get-TypeCible([string]$c) {
    if (-not $c) { return 'aucune' }
    if ($c -like 'ip:*') { return 'reseau' }
    if ($c -match '^COM') { return 'serie' }
    return 'windows'
}

# Traite une requete de l'application web. Rend la cible d'impression
# (eventuellement nouvelle) a utiliser ensuite.
function Invoke-RequeteWeb($Client, [string]$Imprimante) {
    $flux = $Client.GetStream()
    $req = Read-RequeteWeb $flux
    if (-not $req) { return $Imprimante }
    $origine = [string]$req.Entetes['origin']
    $permise = (-not $origine) -or ($Script:OriginesWeb -contains $origine)
    if (-not $permise) {
        Write-Journal ("Requete web refusee depuis l'origine " + $origine)
        Send-ReponseWeb $flux 403 '' (ConvertTo-JsonWeb @{ ok = $false; error = 'origine non autorisee' })
        return $Imprimante
    }
    if ($req.Methode -eq 'OPTIONS') { Send-ReponseWeb $flux 204 $origine ''; return $Imprimante }
    if ($req.TropGros) { Send-ReponseWeb $flux 413 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'trop gros' }); return $Imprimante }

    $nouvelle = Read-Config
    if ($nouvelle) { $Imprimante = $nouvelle }
    $route = ($req.Chemin -split '\?')[0].ToLowerInvariant()
    $heure = (Get-Date).ToString('HH:mm:ss')

    switch ("$($req.Methode) $route") {
        'GET /status' {
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{
                ok = $true; app = 'rapide-passerelle'; version = $Script:Version
                configured = [bool]$Imprimante; printer = (Get-LibelleCible $Imprimante); kind = (Get-TypeCible $Imprimante)
                shared = $Script:PartageAvec
                pc = $env:COMPUTERNAME
            })
        }
        'POST /print' {
            if (-not $Imprimante) { Send-ReponseWeb $flux 502 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'aucune imprimante reglee' }); break }
            if (-not $req.Corps -or $req.Corps.Length -eq 0) { Send-ReponseWeb $flux 400 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'rien a imprimer' }); break }
            $Imprimante = Send-Etiquette $Imprimante ([byte[]]$req.Corps)
            if ($Script:DernierEnvoi) { if ($Script:DernierEnvoi.Partage) { $Script:PartageAvec = ConvertTo-Ascii $Script:DernierEnvoi.Programme } else { $Script:PartageAvec = '' } }
            if ($Script:Envoye) {
                Write-Journal ("Etiquette web imprimee ({0} octets)" -f $req.Corps.Length)
                Say ("  [{0}]  Etiquette (application web) imprimee  ({1} octets)" -f $heure, $req.Corps.Length) 'Green'
                Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $true; printer = (Get-LibelleCible $Imprimante) })
            } else {
                Write-Journal ("Etiquette web : ECHEC - " + $Script:DerniereErreur)
                Say ("  [{0}]  ECHEC (application web) : {1}" -f $heure, $Script:DerniereErreur) 'Red'
                Send-ReponseWeb $flux 502 $origine (ConvertTo-JsonWeb @{ ok = $false; error = (ConvertTo-Ascii $Script:DerniereErreur); printed = [Math]::Max(0, $Script:EtiquettesFaites); waiting = [bool]($Script:DernierEnvoi -and $Script:DernierEnvoi.Promis); state = $Script:EtatImprimante })
            }
        }
        'GET /scan' {
            Say ("  [{0}]  Recherche d'imprimantes reseau demandee par l'application web..." -f $heure) 'Gray'
            $ips = @(Find-ImprimantesReseau 900)
            $liste = @($ips | ForEach-Object { @{ target = "ip:$_"; label = "imprimante reseau $_" } })
            Write-Journal ("Recherche web : {0} imprimante(s) reseau" -f $liste.Count)
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $true; current = $Imprimante; found = $liste })
        }
        'POST /test' {
            $cible = Get-ParametreWeb $req.Chemin 'cible'
            if (-not (Test-CibleWeb $cible)) { Send-ReponseWeb $flux 400 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'cible invalide' }); break }
            $Script:NumeroTestWeb++
            $ok = Send-Octets $cible ([byte[]](Get-TicketEssai $Script:NumeroTestWeb (Get-LibelleCible $cible))) 10
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $ok; number = $Script:NumeroTestWeb; error = (ConvertTo-Ascii $Script:DerniereErreur) })
        }
        'POST /use' {
            $cible = Get-ParametreWeb $req.Chemin 'cible'
            if (-not (Test-CibleWeb $cible)) { Send-ReponseWeb $flux 400 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'cible invalide' }); break }
            Save-Config $cible
            $Imprimante = $cible
            Say ("  [{0}]  Imprimante choisie depuis l'application web : {1}" -f $heure, (Get-LibelleCible $cible)) 'Green'
            Send-ReponseWeb $flux 200 $origine (ConvertTo-JsonWeb @{ ok = $true; printer = (Get-LibelleCible $cible) })
        }
        default {
            Send-ReponseWeb $flux 404 $origine (ConvertTo-JsonWeb @{ ok = $false; error = 'inconnu' })
        }
    }
    return $Imprimante
}

function Read-Client($client) {
    $flux = $client.GetStream()
    # L'application ferme la connexion apres l'envoi ; le delai couvre
    # le cas ou elle la laisse ouverte un instant de plus.
    $flux.ReadTimeout = 4000
    $memoire = New-Object System.IO.MemoryStream
    $tampon = New-Object byte[] 8192
    try {
        while ($true) {
            $n = 0
            try { $n = $flux.Read($tampon, 0, $tampon.Length) } catch { break }
            if ($n -le 0) { break }
            $memoire.Write($tampon, 0, $n)
            # 08/11/2026 - L'application cherche les imprimantes a tickets en
            # envoyant seulement DLE EOT 1 (10 04 01) et attend un octet d'etat.
            # La passerelle repond 0x12 ("imprimante en ligne") : le PC de caisse
            # est ainsi trouve et regle automatiquement. Rien n'est imprime.
            if ($memoire.Length -eq 3) {
                $d = $memoire.ToArray()
                if ($d[0] -eq 0x10 -and $d[1] -eq 0x04 -and $d[2] -eq 0x01) {
                    try { $flux.Write([byte[]](0x12), 0, 1); $flux.Flush() } catch {}
                    return ,([byte[]]@())
                }
            }
        }
        return ,$memoire.ToArray()
    } finally {
        $memoire.Dispose()
    }
}

# Envoie un petit ticket "Passerelle OK" a 127.0.0.1:9100, comme le ferait
# l'iPad : verifie l'ecoute + le chemin vers l'imprimante.
function Send-AutoTest([string]$Cible, [string[]]$Ips) {
    $t = [byte[]](Get-EtiquetteTest -Imprimante (Get-LibelleCible $Cible) -Adresses $Ips -Port $Port -Message 'Passerelle OK')
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $c.Connect('127.0.0.1', $Port)
        $s = $c.GetStream()
        $s.Write($t, 0, $t.Length)
        $s.Flush()
        return $true
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        return $false
    } finally {
        try { $c.Close() } catch {}
    }
}

# Envoie un rapport texte au support. Rend $true si le serveur l'a accepte.
function Send-RapportSupport([string]$Rapport, [string]$Commerce = '') {
    try {
        if ($Rapport.Length -gt 100000) { $Rapport = $Rapport.Substring(0, 100000) }
        try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12 } catch {}
        $corps = @{ p_pc = [string]$env:COMPUTERNAME; p_version = [string]$Script:Version; p_shop = [string]$Commerce; p_report = $Rapport } | ConvertTo-Json -Compress
        $octets = [System.Text.Encoding]::UTF8.GetBytes($corps)
        $entetes = @{ 'apikey' = $Script:CleSupport; 'Authorization' = ('Bearer ' + $Script:CleSupport); 'Content-Type' = 'application/json; charset=utf-8' }
        $r = Invoke-RestMethod -Method Post -Uri $Script:UrlSupport -Headers $entetes -Body $octets -TimeoutSec 20 -ErrorAction Stop
        Write-Journal ("Rapport envoye au support : " + [string]$r)
        return $true
    } catch {
        $Script:DerniereErreur = Get-Raison $_
        Write-Journal ("Rapport non envoye : " + $Script:DerniereErreur)
        return $false
    }
}

# Rapport court construit par la passerelle elle-meme (quand rien n'a marche).
function Get-RapportCourt($d) {
    $l = New-Object System.Collections.Generic.List[string]
    $l.Add("RAPIDE HACCP - rapport de la passerelle v" + $Script:Version + " - " + (Get-Date -Format 'dd/MM/yyyy HH:mm'))
    $os = ''
    try { $os = (Get-CimInstance Win32_OperatingSystem).Caption } catch {}
    $l.Add("PC : " + $env:COMPUTERNAME + "   Windows : " + $os + "   admin : " + (Test-Admin))
    $l.Add("== Files d'impression ==")
    foreach ($f in @($d.Files)) { $l.Add(("  {0} | port {1} | pilote {2} | defaut {3}" -f $f.Name, $f.Port, $f.Driver, $f.Defaut)) }
    $l.Add("== Ports COM ==")
    foreach ($c in @($d.Com)) { $l.Add(("  {0} | {1} | etat {2} | baud {3} | {4}" -f $c.Port, $c.Nom, $c.Etat, $c.Baud, $c.Raison)) }
    $l.Add("== Ports USB sans file : " + (@($d.UsbLibres) -join ', '))
    $l.Add("== USB sans pilote ==")
    foreach ($u in @($d.SansPilote)) { $l.Add(("  {0} | erreur {1} | {2}" -f (ConvertTo-Ascii ([string]$u.Name)), $u.ConfigManagerErrorCode, $u.PNPDeviceID)) }
    $l.Add("== Reseau (port 9100) : " + (@($d.Reseau | ForEach-Object { [string]$_ }) -join ', '))
    $l.Add("== Candidats ==")
    foreach ($c in @($d.Candidats)) { $l.Add(("  note {0} | {1} | {2} | confirme {3}" -f $c.Score, $c.Libelle, $c.Cible, $c.Confirme)) }
    $l.Add("== Essais ==")
    foreach ($e in @($Script:Essais)) { $l.Add(("  TEST {0} | {1} | {2}" -f $e.Numero, $e.Libelle, $e.Resultat)) }
    $l.Add("== Passerelle : version active '" + (Get-VersionActive) + "', tache Windows : " + (Test-TacheFond) + ", ports : " + $Script:PortsOk + " " + $Script:ErreurPorts)
    foreach ($j in @($logFile, (Join-Path $Script:DossierReglages 'passerelle.log')) | Select-Object -Unique) {
        $l.Add("== Journal " + $j + " (50 dernieres lignes) ==")
        try { if (Test-Path $j) { Get-Content -Path $j -Tail 50 | ForEach-Object { $l.Add("  " + $_) } } } catch {}
    }
    return ($l -join "`r`n")
}

function Write-Titre {
    Say ""
    Say "  =====================================================" 'DarkCyan'
    Say ("   RAPIDE HACCP - Passerelle d'impression  v" + $Script:Version) 'Cyan'
    Say "  =====================================================" 'DarkCyan'
    Say ""
}

# Fin de la partie "bibliotheque" (utilisee par Diagnostic-Imprimante.ps1).
if ($Bibliotheque) { return }

# =====================================================================
#  PROGRAMME PRINCIPAL
# =====================================================================
try { $Host.UI.RawUI.WindowTitle = 'RAPIDE HACCP - Passerelle d''impression' } catch {}

# Erreur imprevue : on la note et on laisse le temps de la lire.
# (Un trap vaut pour tout le script, meme place ici : en mode -Bibliotheque
#  on rend l'erreur a Diagnostic-Imprimante.ps1 au lieu de quitter.)
trap {
    if ($Bibliotheque) { break }
    $m = [string]$_.Exception.Message
    try { $m = Get-Raison $_ } catch {}
    try { Write-Journal ("ERREUR imprevue : " + $m) } catch {}
    if (-not $Auto) {
        Say ""
        Say ("  Erreur imprevue : " + $m) 'Red'
        Say "  Lancez Diagnostic-Imprimante.bat et envoyez le fichier a contact@rapidehaccp.fr" 'Red'
        try { Read-Host "  Appuyez sur Entree pour fermer" | Out-Null } catch {}
    }
    exit 2
}

if (-not $Auto) { try { [void][RapideFenetre]::SansSelection() } catch {} }
# Copie installee (tache Windows) : elle a priorite sur toute autre passerelle.
$Script:EstInstallee = [bool]($Auto -and ((Split-Path $PSCommandPath -Parent) -eq $Script:DossierProg))
if (-not $Script:PortsOk) { Write-Journal ("Ports serie : code non charge - " + $Script:ErreurPorts) }

$estAdmin = Test-Admin
$mode = 'normal'
if ($Auto) { $mode = 'auto' } elseif ($ConfigOnly) { $mode = 'configuration' }
Write-Journal ("--- Demarrage v{0}, mode {1}, administrateur : {2}" -f $Script:Version, $mode, $estAdmin)

# ---------------------------------------------------------------------
# 1. Droits administrateur (une seule demande, jamais en mode -Auto)
# ---------------------------------------------------------------------
if (-not $estAdmin -and -not $Auto -and -not $NoElevate) {
    Write-Titre
    Say "  Windows va demander une autorisation (une seule fois) pour :" 'Yellow'
    Say "   - imprimer meme quand le logiciel de caisse garde l'imprimante" 'Yellow'
    Say "   - ouvrir le port 9100 dans le pare-feu (sinon l'iPad est bloque)" 'Yellow'
    Say "   - faire tourner la passerelle toute seule, sans fenetre" 'Yellow'
    $arg = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -NoElevate -ConfigDir "' + $cfgDir + '"'
    if ($ConfigOnly) { $arg += ' -ConfigOnly' }
    if ($Manuel) { $arg += ' -Manuel' }
    if ($Desinstaller) { $arg += ' -Desinstaller' }
    try {
        if ($ConfigOnly) {
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -Verb RunAs -PassThru -Wait -ErrorAction Stop
            Write-Journal "Relance en administrateur (configuration)"
            $code = 0
            try { $code = [int]$p.ExitCode } catch {}
            exit $code
        } else {
            $null = Start-Process -FilePath 'powershell.exe' -ArgumentList $arg -Verb RunAs -ErrorAction Stop
            Write-Journal "Relance en administrateur"
            # 99 = "relance dans une autre fenetre" : le .bat se ferme sans pause.
            exit 99
        }
    } catch {
        Write-Journal ("Autorisation administrateur refusee : " + (Get-Raison $_))
        Say ""
        Say "  Autorisation refusee : on continue quand meme, avec deux limites :" 'Yellow'
        Say "   - le pare-feu de Windows peut empecher l'iPad de joindre ce PC ;" 'Yellow'
        Say "   - une imprimante USB sans pilote ne pourra pas etre installee." 'Yellow'
        Say ""
    }
} else {
    if (-not $Auto) { Write-Titre }
}

# v3.7 : Desinstaller-Imprimante.bat
if ($Desinstaller) {
    if (-not $estAdmin) { Say "  Il faut l'autorisation de Windows : relancez et repondez Oui." 'Red'; exit 1 }
    if ($ConfigOnly -or (Read-OuiNonClair "  Enlever la passerelle d'impression RAPIDE HACCP de ce PC ? [o/n]")) {
        if (Uninstall-Passerelle) { Say "  C'est fait. La caisse et son imprimante n'ont pas ete touchees." 'Green' }
        else { Say "  Tout n'a pas pu etre enleve : redemarrez le PC et relancez." 'Yellow' }
    }
    if (-not $ConfigOnly) { try { Read-Host "  Appuyez sur Entree pour fermer" | Out-Null } catch {} }
    exit 0
}

# ---------------------------------------------------------------------
# 2. Pare-feu
# ---------------------------------------------------------------------
if ($estAdmin -and $Auto) {
    # deja fait a l'installation ; rien a refaire a chaque demarrage
} elseif ($estAdmin) {
    if (Set-RegleParefeu) {
        $msg = "Pare-feu : regle '" + $Script:NomRegle + "' (TCP 9100, reseau local) creee."
        Write-Journal $msg
        if (-not $Auto) { Say ("  " + $msg) 'Green' }
    } else {
        Write-Journal "Pare-feu : echec de la creation de la regle"
        if (-not $Auto) { Say "  Pare-feu : impossible de creer la regle (voir le journal)." 'Red' }
    }
    $nb = Disable-BlocagesPowershell
    if ($nb -gt 0) {
        Write-Journal "Pare-feu : $nb regle(s) qui bloquaient PowerShell desactivee(s)"
        if (-not $Auto) { Say "  Pare-feu : $nb ancienne(s) regle(s) qui bloquaient la passerelle desactivee(s)." 'Green' }
    }
} elseif (-not $Auto) {
    if (Test-RegleParefeu) { Say "  Pare-feu : regle deja en place." 'Gray' }
    else { Say "  Pare-feu : pas de regle (sans droits administrateur). Si Windows demande," 'Yellow'; Say "  cliquez 'Autoriser l'acces'." 'Yellow' }
}

# ---------------------------------------------------------------------
# 3. Choix de l'imprimante
# ---------------------------------------------------------------------
$imprimante = Read-Config
$ips = @(Get-AdressesPc)

if ($Auto) {
    # v3.7 : la passerelle installee (tache Windows) s'en occupe ; un ancien
    # raccourci de demarrage ne doit pas prendre sa place.
    if (-not $Script:EstInstallee -and (Test-TacheFond)) {
        Write-Journal "La passerelle installee (tache Windows) s'en occupe : cette copie s'arrete"
        exit 0
    }
    if ($imprimante) {
        # On garde la configuration : l'imprimante est peut-etre eteinte.
        if (-not (Test-CiblePresente $imprimante)) { Write-Journal ("Imprimante enregistree non detectee pour l'instant (conservee) : " + $imprimante) }
    } else {
        $s = Find-CibleSilencieuse $estAdmin
        if ($s) {
            $imprimante = $s.Cible
            if ($s.Confirme) { Save-Config $imprimante }
            Write-Journal ("Mode auto : imprimante choisie sans question : {0} (confirmee : {1})" -f $s.Libelle, $s.Confirme)
        } else {
            Write-Journal "Mode auto : aucune imprimante configuree ni detectee. Lancez RAPIDE-Imprimante.bat."
        }
    }
} else {
    $installee = Read-ConfigDe (Join-Path $Script:DossierReglages 'imprimante.txt')
    if ($installee) { $imprimante = $installee }
    if (-not $estAdmin -and (Test-TacheFond)) {
        Say "  La passerelle est deja installee et tourne toute seule." 'Green'
        Say "  Pour changer d'imprimante : relancez ce programme et repondez Oui a Windows." 'Yellow'
        if (Send-AutoTest $imprimante $ips) { Say "  Un ticket 'Passerelle OK' doit sortir." 'Green' }
        Read-Host "  Appuyez sur Entree pour fermer" | Out-Null
        exit 0
    }
    # Une ancienne version encore en marche garderait le port 9100 et l'imprimante.
    if ((Stop-AnciennesPasserelles) -gt 0) { Say "  Ancienne version arretee : celle-ci la remplace." 'Gray' }
    $imprimante = Invoke-Reglage $imprimante $estAdmin $ips
    if (-not $imprimante) {
        Write-Journal "Aucune imprimante trouvee"
        # Rien de nouveau : on relance la passerelle comme elle etait.
        if (Test-TacheFond) { try { Start-ScheduledTask -TaskName $Script:NomTacheFond -ErrorAction Stop } catch {} }
        Say ""
        Read-Host "  Appuyez sur Entree pour fermer" | Out-Null
        exit 1
    }
    Save-Config $imprimante
    if ($estAdmin) {
        Say ""
        Say "  Derniere etape : la passerelle va tourner toute seule, sans fenetre..." 'White'
        Set-AutorisationNavigateurs $true
        if (Install-Fond $imprimante) {
            Remove-PartageInutile $estAdmin
            Show-Fin $ips
            if (-not $ConfigOnly) { Read-Host "  Appuyez sur Entree pour fermer cette fenetre" | Out-Null }
            exit 0
        }
        Say ("  Impossible en arriere-plan (" + $Script:DerniereErreur + ") : on continue dans cette fenetre.") 'Yellow'
    }
    if ($ConfigOnly) { exit 0 }        # l'installateur Caisse la lance lui-meme
    [void](New-RaccourciDemarrage)
}

# ---------------------------------------------------------------------
# 4. Adresse IP a saisir dans l'application
# ---------------------------------------------------------------------
if (-not $Auto) { Show-Adresses $ips }
Write-Journal ("Adresses de ce PC : " + ($ips -join ', '))

# ---------------------------------------------------------------------
# 5. Ecoute
# ---------------------------------------------------------------------
$listener = Start-Ecoute
if (-not $listener -and $Script:EstInstallee) {
    # Une ancienne passerelle (kit Caisse, ancien dossier) a demarre avant : on la remplace.
    for ($i = 0; $i -lt 5 -and -not $listener; $i++) {
        if ((Stop-ProcessusPasserelles) -eq 0) { Start-Sleep -Seconds 2 }
        $listener = Start-Ecoute
    }
}
$web = Start-EcouteWeb
if (-not $listener -and -not $web) {
    $prop = Get-ProprietairePort
    Write-Journal ("Port $Port deja utilise par : " + $prop + " - arret")
    if ($Auto) { exit 1 }
    Say ""
    if ($prop -match '(?i)^powershell') {
        Say "  La passerelle tourne deja en arriere-plan (demarrage avec Windows)." 'Green'
        Say "  Vous pouvez fermer cette fenetre." 'White'
    } else {
        Say ("  Impossible d'ouvrir le port $Port : il est utilise par '" + $prop + "'.") 'Red'
        Say "  Fermez ce logiciel, ou contactez RAPIDE HACCP." 'Red'
    }
    Read-Host "  Appuyez sur Entree pour fermer" | Out-Null
    exit 1
}
if (-not $listener) { Write-Journal ("Port $Port utilise par '" + (Get-ProprietairePort) + "' : l'application web marche, pas l'iPhone / l'iPad (nouvel essai toutes les 30 s)") }

Write-Journal ("Passerelle active sur le port {0}, imprimante : {1}" -f $Port, $imprimante)
if ($web) { Write-Journal ("Serveur web local actif sur 127.0.0.1:{0}" -f $Script:PortWeb) }
Say ""
Say "  Passerelle active. Laissez cette fenetre ouverte." 'Green'
Say ("  Imprimante : " + (Get-LibelleCible $imprimante)) 'Gray'
Say "  (Ctrl + C pour arreter)" 'DarkGray'
Say ""

$compteur = 0
$erreursEcoute = 0
$prochaineEcoute = (Get-Date).AddSeconds(30)
try {
    while ($true) {
        if ((-not $listener -or -not $web) -and (Get-Date) -ge $prochaineEcoute) {
            if (-not $listener) { $listener = Start-Ecoute }
            if (-not $web) { $web = Start-EcouteWeb }
            $prochaineEcoute = (Get-Date).AddSeconds(30)
        }
        # Les deux ecoutes a tour de role : une requete web n'attend pas
        # une etiquette 9100, et inversement.
        if ($web -and $web.Pending()) {
            $wc = $null
            try {
                $wc = $web.AcceptTcpClient()
                $imprimante = Invoke-RequeteWeb $wc $imprimante
            } catch {
                Write-Journal ("Erreur web : " + (Get-Raison $_))
            } finally {
                try { if ($wc) { $wc.Close() } } catch {}
            }
            continue
        }
        Complete-Images
        if (-not $listener -or -not $listener.Pending()) { Start-Sleep -Milliseconds 40; continue }
        $client = $null
        try {
            $client = $listener.AcceptTcpClient()
            $erreursEcoute = 0
        } catch {
            $erreursEcoute++
            Write-Journal ("Erreur d'ecoute : " + (Get-Raison $_))
            Start-Sleep -Seconds 1
            if ($erreursEcoute -ge 5) {
                try { $listener.Stop() } catch {}
                $listener = Start-Ecoute
                $erreursEcoute = 0
            }
            continue
        }

        $depuis = '?'
        $octets = $null
        try {
            $depuis = ([System.Net.IPEndPoint]$client.Client.RemoteEndPoint).Address.ToString()
            $octets = [byte[]](Read-Client $client)
        } catch {
            Write-Journal ("Erreur de reception depuis {0} : {1}" -f $depuis, (Get-Raison $_))
        } finally {
            try { $client.Close() } catch {}
        }
        if (-not $octets -or $octets.Length -eq 0) { continue }

        # La configuration a peut-etre change (nouvelle recherche lancee a cote).
        $nouvelle = Read-Config
        if ($nouvelle -and $nouvelle -ne $imprimante) {
            Write-Journal ("Nouvelle imprimante enregistree prise en compte : " + $nouvelle)
            $imprimante = $nouvelle
        }
        $heure = (Get-Date).ToString('HH:mm:ss')
        if (-not $imprimante) {
            Write-Journal ("Etiquette recue depuis {0} mais aucune imprimante configuree" -f $depuis)
            Say ("  [{0}]  Aucune imprimante configuree : lancez RAPIDE-Imprimante.bat" -f $heure) 'Red'
            continue
        }

        $imprimante = Send-Etiquette $imprimante $octets
        $envoye = $Script:Envoye
        $compteur++
        if ($envoye) {
            Write-Journal ("Etiquette #{0} imprimee ({1} octets, depuis {2})" -f $compteur, $octets.Length, $depuis)
            Say ("  [{0}]  Etiquette #{1} imprimee  ({2} octets, depuis {3})" -f $heure, $compteur, $octets.Length, $depuis) 'Green'
        } else {
            Write-Journal ("Etiquette #{0} : ECHEC - {1}" -f $compteur, $Script:DerniereErreur)
            Say ("  [{0}]  ECHEC de l'impression : {1}" -f $heure, $Script:DerniereErreur) 'Red'
        }
    }
} finally {
    try { if ($listener) { $listener.Stop() } } catch {}
    try { if ($web) { $web.Stop() } } catch {}
    Write-Journal "Passerelle arretee"
}
