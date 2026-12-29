using System;
using System.Drawing;
using System.Windows.Forms;
using System.Runtime.InteropServices;
using System.Diagnostics;
using System.IO;
using P=System.IntPtr;

public sealed class CinemaWindow : Form {
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern bool SetDllDirectory(string path);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern IntPtr libvlc_new(int n,[MarshalAs(UnmanagedType.LPArray,ArraySubType=UnmanagedType.LPStr)]string[] args);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern IntPtr libvlc_media_new_location(IntPtr i,string url);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern IntPtr libvlc_media_player_new_from_media(IntPtr m);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_media_player_set_hwnd(IntPtr p,IntPtr h);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern int libvlc_media_player_play(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern int libvlc_media_player_get_state(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern long libvlc_media_player_get_time(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern long libvlc_media_player_get_length(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_media_player_set_time(IntPtr p,long ms);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_media_player_pause(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_media_player_set_pause(IntPtr p,int pause);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern uint libvlc_media_player_has_vout(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_media_player_stop(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_media_player_release(IntPtr p);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_media_release(IntPtr m);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_release(IntPtr i);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_video_set_mouse_input(IntPtr p,uint b);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_video_set_key_input(IntPtr p,uint b);
    [DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] static extern void libvlc_audio_set_mute(IntPtr p,int b);

    readonly Color ink=Color.FromArgb(13,20,31), mint=Color.FromArgb(122,229,206), normal=Color.FromArgb(30,43,61);
    readonly FlowLayoutPanel choices=new FlowLayoutPanel();
    readonly Panel sidebar=new Panel(), stage=new Panel(), bar=new Panel(), canvas=new Panel();
    readonly Panel a=new Panel(), b=new Panel();
    readonly Label summary=new Label(), clock=new Label(), caption=new Label();
    readonly Button pause=new Button(), fullscreen=new Button(), drawer=new Button(), order=new Button(), next=new Button();
    readonly Button[] episodes;
    readonly Timer timer=new Timer();
    readonly Stopwatch wait=new Stopwatch();
    readonly bool testMode;
    P engine=P.Zero, active=P.Zero, pending=P.Zero;
    bool full, reversed, stopped, wasPlaying, showingList;
    Rectangle previousBounds;
    FormWindowState previousState;
    int current, target, epoch;
    Panel foreground;
    string label;
    long idle;
    Point mouse;

    static void Send(string s) {
        Console.WriteLine(s);
        Console.Out.Flush();
    }

    CinemaWindow(string path,int count,string title,bool test) {
        if(count<1 || count>5000)throw new ArgumentOutOfRangeException("count");
        testMode=test;
        if(!SetDllDirectory(path))throw new IOException("VLC directory not available.");
        var opts=test ? new[]{"--quiet","--no-audio","--vout=dummy","--network-caching=300"}
                      : new[]{"--quiet","--no-video-title-show","--network-caching=900"};
        engine=libvlc_new(opts.Length,opts);
        if(engine==P.Zero)throw new InvalidOperationException("VLC unavailable.");
        label=title;
        Text="CineIsle · "+title;
        Font=new Font("Microsoft YaHei UI",10f);
        BackColor=ink;ForeColor=Color.White;
        ClientSize=new Size(1088,640);
        MinimumSize=new Size(660,380);
        StartPosition=FormStartPosition.CenterScreen;
        KeyPreview=true;
        stage.Dock=DockStyle.Fill;
        sidebar.Width=342;sidebar.Dock=DockStyle.Right;sidebar.Visible=false;
        Controls.Add(stage);Controls.Add(sidebar);
        bar.Dock=DockStyle.Bottom;bar.Height=58;
        canvas.Dock=DockStyle.Fill;canvas.BackColor=Color.Black;
        a.Dock=b.Dock=DockStyle.Fill;
        a.BackColor=b.BackColor=Color.Black;
        canvas.Controls.Add(a);canvas.Controls.Add(b);
        foreground=a;
        stage.Controls.Add(canvas);stage.Controls.Add(bar);
        Make(bar,pause,"暂停",10,11,66);
        Make(bar,next,"下一集",82,11,74);
        Make(bar,drawer,"选集  E",0,11,78);
        Make(bar,fullscreen,"全屏  F",0,11,82);
        clock.SetBounds(166,11,168,36);clock.TextAlign=ContentAlignment.MiddleLeft;
        bar.Controls.Add(clock);
        summary.AutoEllipsis=true;summary.TextAlign=ContentAlignment.MiddleRight;
        bar.Controls.Add(summary);
        bar.Resize+=delegate{Arrange();};
        caption.SetBounds(14,11,165,40);caption.TextAlign=ContentAlignment.MiddleLeft;
        sidebar.Controls.Add(caption);
        Make(sidebar,order,"正序",184,13,62);
        Button close=new Button();
        Make(sidebar,close,"关闭",254,13,68);
        choices.AutoScroll=true;choices.WrapContents=true;
        choices.SetBounds(10,66,322,532);
        choices.Anchor=AnchorStyles.Left|AnchorStyles.Top|AnchorStyles.Bottom|AnchorStyles.Right;
        sidebar.Controls.Add(choices);
        episodes=new Button[count];
        for(int n=1;n<=count;n++){
            int number=n;
            var button=new Button();
            Make(choices,button,n.ToString("00"),0,0,51);
            button.Height=44;button.Margin=new Padding(4);
            button.AccessibleName="第 "+n+" 集";
            button.Click+=delegate{SelectEpisode(number);};
            episodes[n-1]=button;
        }
        order.Click+=delegate{ReverseOrder();};
        close.Click+=delegate{ShowList(false);};
        drawer.Click+=delegate{ShowList(!showingList);};
        pause.Click+=delegate{PauseOrRetry();};
        next.Click+=delegate{if(current>0)SelectEpisode(current+1);};
        fullscreen.Click+=delegate{ToggleFull();};
        a.DoubleClick+=delegate{ToggleFull();};b.DoubleClick+=delegate{ToggleFull();};
        FormClosing+=delegate{ReleaseAll();};
        timer.Interval=75;
        timer.Tick+=delegate{TickPlayer();};
        Arrange();MarkSelection();
    }

    void Make(Control parent,Button btn,string title,int x,int y,int w) {
        btn.Text=title;btn.SetBounds(x,y,w,36);
        btn.FlatStyle=FlatStyle.Flat;btn.FlatAppearance.BorderSize=0;
        btn.ForeColor=Color.White;btn.BackColor=normal;
        btn.UseVisualStyleBackColor=false;btn.Cursor=Cursors.Hand;
        parent.Controls.Add(btn);
    }
    void Arrange() {
        int width=bar.ClientSize.Width;
        fullscreen.Left=width-94;drawer.Left=width-180;
        clock.Visible=width>=520;
        summary.Visible=width>=660;
        summary.SetBounds(332,10,Math.Max(0,width-524),36);
        if(showingList&&width<355){clock.Visible=false;next.Visible=false;}else{next.Visible=true;}
    }
    void ReverseOrder(){
        reversed=!reversed;order.Text=reversed?"倒序":"正序";
        choices.SuspendLayout();
        choices.Controls.Clear();
        for(int i=0;i<episodes.Length;i++)choices.Controls.Add(episodes[reversed?episodes.Length-1-i:i]);
        choices.ResumeLayout(true);
        choices.AutoScrollPosition=new Point(0,0);
    }
    void MarkSelection(){
        for(int i=0;i<episodes.Length;i++){
            bool selected=i==current-1;
            episodes[i].BackColor=selected?mint:(i==target-1?Color.FromArgb(47,90,94):normal);
            episodes[i].ForeColor=selected?ink:Color.White;
        }
        caption.Text=current>0?"选集 · 当前第 "+current+" 集":"选集 · 共 "+episodes.Length+" 集";
        next.Enabled=target==0&&current>0&&current<episodes.Length;
    }

    void ShowList(bool value) {
        showingList=value;sidebar.Visible=value;
        Wake();Arrange();
        if(value){
            int k=current>0?current-1:Math.Max(0,target-1);
            choices.ScrollControlIntoView(episodes[k]);
            episodes[k].Focus();
        } else stage.Focus();
    }
    void Wake(){
        idle=Environment.TickCount & 0x7fffffff;
        bar.Visible=true;
    }
    void ToggleFull() {
        if(!full){
            previousState=WindowState;
            previousBounds=WindowState==FormWindowState.Normal?Bounds:RestoreBounds;
            var screen=Screen.FromControl(this).Bounds;
            WindowState=FormWindowState.Normal;
            FormBorderStyle=FormBorderStyle.None;
            Bounds=screen;
        }else{
            ShowList(false);
            FormBorderStyle=FormBorderStyle.Sizable;
            Bounds=previousBounds;WindowState=previousState;
        }
        full=!full;
        fullscreen.Text=full?"退出 F":"全屏  F";
        Wake();
    }
    void PauseOrRetry(){
        Wake();
        if(target!=0)return;
        if(active==P.Zero){if(lastFailed>0)SelectEpisode(lastFailed);return;}
        if(libvlc_media_player_get_state(active)>=5){SelectEpisode(current);return;}
        libvlc_media_player_pause(active);
    }
    protected override bool ProcessCmdKey(ref Message m,Keys key){
        if(key==Keys.Escape){
            if(showingList)ShowList(false);else if(full)ToggleFull();else Close();
            return true;
        }
        if(key==Keys.F){ToggleFull();return true;}
        if(key==Keys.E){ShowList(!showingList);return true;}
        if(key==Keys.Space&&!showingList){PauseOrRetry();return true;}
        if(!showingList&&active!=P.Zero&&(key==Keys.Left||key==Keys.Right)){
            long to=libvlc_media_player_get_time(active)+(key==Keys.Left?-10000:10000);
            libvlc_media_player_set_time(active,Math.Max(0L,to));Wake();return true;
        }
        return base.ProcessCmdKey(ref m,key);
    }

    static void FreePlayer(ref P p){
        if(p==P.Zero)return;
        var tmp=p;p=P.Zero;
        libvlc_media_player_stop(tmp);libvlc_media_player_release(tmp);
    }

    int lastFailed;
    void SelectEpisode(int n){
        if(n<1||n>episodes.Length||stopped)return;
        ShowList(false);
        if(n==target)return;
        if(n==current&&active!=P.Zero&&libvlc_media_player_get_state(active)<5){
            if(target!=0){Send("CANCEL "+epoch);Fail("CANCELLED");}
            return;
        }
        FreePlayer(ref pending);
        if(target==0&&active!=P.Zero){
            wasPlaying=libvlc_media_player_get_state(active)==3;
            if(wasPlaying)libvlc_media_player_set_pause(active,1);
        }
        epoch++;target=n;
        wait.Restart();
        summary.Text="正在解析第 "+n+" 集";
        Text="CineIsle · "+label+" · "+summary.Text;
        pause.Enabled=false;
        MarkSelection();
        if(!testMode)Send("LOAD "+epoch+" "+n);
    }

    void Fail(string reason){
        FreePlayer(ref pending);
        lastFailed=target;target=0;pause.Enabled=true;
        if(active!=P.Zero&&wasPlaying)libvlc_media_player_set_pause(active,0);
        if(active==P.Zero)pause.Text="重试";
        summary.Text=reason=="CANCELLED"?"已取消切换":reason=="LOGIN_REQUIRED"?"此片源需要登录":
            reason=="VERIFICATION_REQUIRED"?"需要验证":"第 "+lastFailed+" 集暂不可用";
        Text="CineIsle · "+label+" · "+summary.Text;
        Wake();MarkSelection();
    }

    static bool Allowed(string url){
        Uri u;
        if(!Uri.TryCreate(url,UriKind.Absolute,out u))return false;
        return u.Scheme=="https"&&u.IsDefaultPort&&u.UserInfo==""&&u.Fragment==""&&
            ((u.Host=="v.cdnlz14.com"&&u.AbsolutePath.EndsWith(".m3u8",StringComparison.OrdinalIgnoreCase))||
             (u.Host=="3ee59f732c9ba3662a3f6c18b60061d3.r2.cloudflarestorage.com"&&u.AbsolutePath.EndsWith(".mp4",StringComparison.OrdinalIgnoreCase)));
    }
    void MessageFromHost(string line){
        if(stopped)return;
        if(line==null){Close();return;}
        var parts=line.Split(new[]{'\t'},3);
        int serial;
        if(parts.Length!=3||!int.TryParse(parts[1],out serial)||serial!=epoch||target==0)return;
        if(parts[0]=="FAIL"){Fail(parts[2]);return;}
        if(parts[0]!="MEDIA")return;
        if(!Allowed(parts[2])){Fail("POLICY_DENIED");return;}
        OpenMedia(parts[2]);
    }
    void OpenMedia(string url){
        FreePlayer(ref pending);
        var media=libvlc_media_new_location(engine,url);
        if(media==P.Zero){Reject();return;}
        pending=libvlc_media_player_new_from_media(media);
        libvlc_media_release(media);
        if(pending==P.Zero){Reject();return;}
        Panel dest=foreground==a?b:a;
        if(!testMode){
            libvlc_media_player_set_hwnd(pending,dest.Handle);
            libvlc_video_set_key_input(pending,0);
            libvlc_video_set_mouse_input(pending,0);
            libvlc_audio_set_mute(pending,1);
        }
        wait.Restart();summary.Text="正在加载第 "+target+" 集";
        if(libvlc_media_player_play(pending)!=0)Reject();
    }
    void Reject(){
        FreePlayer(ref pending);
        wait.Restart();
        if(!testMode)Send("REJECT "+epoch);
    }
    static string Stamp(long ms){
        long seconds=Math.Max(0,ms/1000);
        return (seconds/60)+":"+(seconds%60).ToString("00");
    }
    void TickPlayer(){
        if(stopped)return;
        if(pending!=P.Zero){
            if(libvlc_media_player_has_vout(pending)>0&&libvlc_media_player_get_time(pending)>0){
                var preceding=active;active=pending;pending=P.Zero;
                foreground=foreground==a?b:a;
                foreground.BringToFront();
                FreePlayer(ref preceding);
                if(!testMode)libvlc_audio_set_mute(active,0);
                current=target;target=0;pause.Enabled=true;
                summary.Text="第 "+current+" 集";
                Text="CineIsle · "+label+" · "+summary.Text;
                MarkSelection();Wake();
                if(!testMode)Send("READY "+epoch);
            } else if(libvlc_media_player_get_state(pending)>=5||wait.ElapsedMilliseconds>25000)Reject();
        }
        if(target!=0&&pending==P.Zero&&wait.ElapsedMilliseconds>65000){
            Send("CANCEL "+epoch);Fail("TIMEOUT");
        }
        if(active!=P.Zero){
            int state=libvlc_media_player_get_state(active);
            clock.Text=Stamp(libvlc_media_player_get_time(active))+" / "+Stamp(libvlc_media_player_get_length(active));
            pause.Text=state==4?"播放":state>=5?"重播":"暂停";
            if(!testMode && full && !showingList && state==3 && target==0){
                if(mouse!=Cursor.Position){mouse=Cursor.Position;Wake();}
                if((Environment.TickCount&0x7fffffff)-idle>4000&&!bar.Bounds.Contains(stage.PointToClient(mouse)))bar.Visible=false;
            }else if(!bar.Visible)Wake();
        }
    }
    void ReleaseAll(){
        if(stopped)return;stopped=true;timer.Stop();timer.Dispose();
        FreePlayer(ref pending);FreePlayer(ref active);
        if(engine!=P.Zero){libvlc_release(engine);engine=P.Zero;}
    }

    public static void Run(string root,int count,string label,int first){
        Application.EnableVisualStyles();
        using(var window=new CinemaWindow(root,count,label,false)){
            window.Shown+=delegate{
                window.timer.Start();
                var reader=new System.Threading.Thread(delegate(){
                    try{
                        while(true){
                            string msg=Console.ReadLine();
                            window.BeginInvoke((Action)(()=>window.MessageFromHost(msg)));
                            if(msg==null)return;
                        }
                    }catch(InvalidOperationException){}
                });
                reader.IsBackground=true;reader.Start();
                window.SelectEpisode(first);
            };
            Application.Run(window);
        }
    }
    static void Check(bool ok,string test){
        if(!ok)throw new InvalidOperationException("Failed: "+test);
    }
    void Pump(int number){
        var t=Stopwatch.StartNew();
        while(t.ElapsedMilliseconds<7000&&current!=number){
            TickPlayer();Application.DoEvents();System.Threading.Thread.Sleep(30);
        }
        Check(current==number,"decode episode "+number);
    }
    public static void SelfTest(string root,string fixture){
        if(!File.Exists(fixture)||Path.GetExtension(fixture)!=".mp4")throw new IOException("Need a local MP4");
        string clip=new Uri(Path.GetFullPath(fixture)).AbsoluteUri;
        using(var w=new CinemaWindow(root,28,"Local preview",true)){
            try{
                P handle=w.Handle;
                w.SelectEpisode(3);w.OpenMedia(clip);w.Pump(3);
                w.ToggleFull();w.ShowList(true);
                Check(w.full&&w.showingList&&w.episodes[2].BackColor==w.mint,"active episode");
                w.SelectEpisode(3);Check(w.target==0&&!w.showingList,"no duplicate switch");
                w.SelectEpisode(10);int old=w.epoch;w.SelectEpisode(9);
                w.MessageFromHost("FAIL\t"+old+"\tTIMEOUT");Check(w.target==9,"stale");
                w.OpenMedia(clip);w.Pump(9);
                Check(w.Handle==handle&&w.full&&!w.showingList,"stable fullscreen");
                w.ShowList(true);w.ReverseOrder();
                Check(w.choices.Controls[0]==w.episodes[27],"reverse");
                w.SelectEpisode(28);w.OpenMedia(clip);w.Pump(28);
                Check(!w.next.Enabled&&w.full,"last");
                w.SelectEpisode(2);w.MessageFromHost("MEDIA\t"+w.epoch+"\thttps://example.org/index.html");
                Check(w.current==28&&w.full&&w.target==0,"failure keeps previous");
                w.ToggleFull();Check(!w.full&&w.current==28,"restore");
                Send("PASS silent VLC frames, 3->9->28, fullscreen, stale requests, order, next, failure, restore");
            }finally{w.ReleaseAll();}
        }
    }
}

