classdef DynaScene < handle
%DYNASCENE  First-person 3D environments for the Dyna replay task.
%
%   Renders each MDP state as a place the subject appears to be standing
%   in, drawn with a perspective camera inside a closed room.  Choices are
%   made with the LEFT / RIGHT controls; the rooms deliberately contain NO
%   visible doors, corridors or forks, so the subject cannot see where a
%   choice leads and can only learn the transition structure from
%   experience.  Leaving a room is animated as a turn plus a few steps
%   forward into darkness, and arriving is animated as a walk out of
%   darkness, which sells the movement without ever showing an exit.
%
%   Requirements: base MATLAB only (R2019b or newer for the graphics used
%   here).  No toolboxes.  All textures are generated procedurally by
%   DynaTextures, so there are no asset files.
%
%   Typical use
%       ax = uiaxes(fig);
%       sc = DynaScene(ax);
%       sc.prebuild(sc.allKeys(), fig);   % pay the build cost once
%       sc.enter('Root_A');               % subject is in Ember Vault
%       sc.depart('Left');                % turn, walk, fade to black
%       sc.setReward('Out_A_Left', 10);   % dress the outcome room
%       sc.enter('Out_A_Left');           % arrive there
%
%   Scene keys match the state names used by DynaReplayTask:
%       'Root_A' ... 'Root_D'      the four root states
%       'Out_A_Left' ...           the eight terminal outcome states
%
%   Preview everything without running the task:
%       DynaScene.demo
%
%   See also DYNATEXTURES, DYNAREPLAYTASK.

    properties (SetAccess = private)
        Ax                        % target uiaxes / axes
        Groups   = struct()       % key -> hggroup holding that room
        Lights   = struct()       % key -> array of light handles
        Cams     = struct()       % key -> struct('pos','tgt','va')
        Limits   = struct()       % key -> struct('x','y','z')
        Ambient  = struct()       % key -> background colour
        Rewards  = struct()       % key -> hggroup holding reward props
        Current  = ''
        FadeQuad = gobjects(0)
    end

    properties
        TurnDuration   = 0.26     % seconds, pivot toward the chosen side
        WalkDuration   = 0.42     % seconds, steps forward into darkness
        ArriveDuration = 0.60     % seconds, walk out of darkness
        TextureSize    = 192      % pixels per texture edge
        Animate        = true     % false = instant cuts (fast piloting)
    end

    properties (Constant)
        Letters = 'ABCD';
    end

    methods
        % ===============================================================
        %  Construction
        % ===============================================================
        function obj = DynaScene(ax)
            obj.Ax = ax;
            ax.Units = 'pixels';
            ax.Color = [0.02 0.02 0.03];
            ax.XColor = 'none'; ax.YColor = 'none'; ax.ZColor = 'none';
            ax.Box = 'off';
            ax.XTick = []; ax.YTick = []; ax.ZTick = [];
            ax.Clipping = 'off';
            ax.SortMethod = 'depth';
            ax.Projection = 'perspective';
            ax.DataAspectRatio = [1 1 1];
            ax.DataAspectRatioMode = 'manual';
            ax.CameraPositionMode = 'manual';
            ax.CameraTargetMode = 'manual';
            ax.CameraUpVectorMode = 'manual';
            ax.CameraViewAngleMode = 'manual';
            ax.CameraUpVector = [0 0 1];
            try %#ok<TRYNC>
                ax.Toolbar = [];
                disableDefaultInteractivity(ax);
            end
        end

        function k = allKeys(obj)
            %ALLKEYS  Every scene the task can ask for, in build order.
            k = {};
            for i = 1:4
                k{end+1} = obj.rootKey(i); %#ok<AGROW>
            end
            for i = 1:4
                L = obj.Letters(i);
                k{end+1} = sprintf('Out_%s_Left', L);  %#ok<AGROW>
                k{end+1} = sprintf('Out_%s_Right', L); %#ok<AGROW>
            end
        end

        function key = rootKey(obj, idx)
            key = sprintf('Root_%s', obj.Letters(idx));
        end

        function prebuild(obj, keys, parentFig)
            %PREBUILD  Build scenes up front so no trial pays a build cost.
            %   Building on demand would add tens to hundreds of
            %   milliseconds to the first visit of each state, which would
            %   confound reaction times.  Do it once, before the block.
            if nargin < 2 || isempty(keys), keys = obj.allKeys(); end
            if ischar(keys), keys = {keys}; end
            todo = keys(~cellfun(@(k) isfield(obj.Groups, k), keys));
            if isempty(todo), return; end

            d = [];
            if nargin >= 3 && ~isempty(parentFig) && isvalid(parentFig)
                try %#ok<TRYNC>
                    d = uiprogressdlg(parentFig, 'Title', 'Preparing environments', ...
                        'Message', 'Generating textures and geometry...', ...
                        'Indeterminate', 'off', 'Cancelable', 'off');
                end
            end
            for i = 1:numel(todo)
                obj.ensure(todo{i});
                if ~isempty(d) && isvalid(d)
                    d.Value = i / numel(todo);
                    d.Message = sprintf('Building %s  (%d of %d)', ...
                        strrep(todo{i}, '_', ' '), i, numel(todo));
                end
            end
            if ~isempty(d) && isvalid(d), close(d); end
        end

        % ===============================================================
        %  Public transitions
        % ===============================================================
        function enter(obj, key)
            %ENTER  Arrive in a place: walk forward out of the darkness.
            obj.ensure(key);
            obj.setFade(1);
            obj.show(key);
            obj.setFade(1);      % re-pin: SHOW moved the camera
            if ~obj.Animate
                obj.applyCam(obj.Cams.(key), 0, 0, 0);
                obj.setFade(0); drawnow; return;
            end
            c = obj.Cams.(key);
            obj.animate(obj.ArriveDuration, @(t) obj.arriveFrame(c, t));
            obj.applyCam(c, 0, 0, 0);
            obj.setFade(0);
            drawnow;
        end

        function depart(obj, side)
            %DEPART  Turn toward the chosen side and walk into darkness.
            %   Nothing is revealed by the turn: the room is closed on all
            %   four sides, so the subject sees only wall going past.
            if isempty(obj.Current), return; end
            c = obj.Cams.(obj.Current);
            sgn = 1;
            if strcmpi(side, 'Left'), sgn = -1; end
            if ~obj.Animate
                obj.setFade(1); obj.hideAll(); drawnow; return;
            end
            obj.animate(obj.TurnDuration, ...
                @(t) obj.applyCam(c, sgn * 30 * obj.ease(t), 0.18 * obj.ease(t), 0));
            obj.animate(obj.WalkDuration, @(t) obj.departFrame(c, sgn, t));
            obj.setFade(1);
            obj.hideAll();
            drawnow;
        end

        function blackout(obj, fadeIt)
            %BLACKOUT  Go to black, optionally without animating.
            if nargin < 2, fadeIt = true; end
            if fadeIt && obj.Animate && ~isempty(obj.Current)
                c = obj.Cams.(obj.Current);
                obj.animate(0.25, @(t) obj.fadeFrame(c, t));
            end
            obj.setFade(1);
            obj.hideAll();
            drawnow;
        end

        function setReward(obj, key, value, delivered)
            %SETREWARD  Dress an outcome room with its reward for this trial.
            %   VALUE is the magnitude actually delivered.  DELIVERED false
            %   draws the omission version of the room (cold, extinguished)
            %   which is what a stochastic no-reward trial should look like.
            if nargin < 4, delivered = value > 0; end
            obj.ensure(key);
            g = obj.Groups.(key);
            if isfield(obj.Rewards, key) && ~isempty(obj.Rewards.(key)) ...
                    && isvalid(obj.Rewards.(key))
                delete(obj.Rewards.(key));
            end
            rg = hggroup('Parent', g);
            obj.Rewards.(key) = rg;
            S = obj.spec(key);
            obj.buildReward(rg, S, value, delivered);
            obj.setLights(key, strcmp(obj.Current, key));
        end

        function name = placeName(obj, key)
            S = obj.spec(key);
            name = S.Name;
        end
    end

    % ===================================================================
    %  Animation internals
    % ===================================================================
    methods (Access = private)

        function animate(obj, dur, frameFcn)
            %ANIMATE  Time based, so motion lasts DUR regardless of speed.
            t0 = tic; t = 0;
            while t < 1
                t = min(1, toc(t0) / dur);
                frameFcn(t);
                drawnow limitrate
                pause(0.006);
            end
            frameFcn(1);
        end

        function arriveFrame(obj, c, t)
            e = obj.ease(t);
            bob = 0.018 * sin(t * pi * 2.2) * (1 - t);
            obj.applyCam(c, 0, -0.85 * (1 - e), bob);
            obj.setFade(max(0, 1 - t * 1.7));
        end

        function departFrame(obj, c, sgn, t)
            e = obj.ease(t);
            bob = 0.022 * sin(t * pi * 3.4);
            obj.applyCam(c, sgn * 30, 0.18 + 1.9 * e, bob);
            obj.setFade(min(1, t * 1.35));
        end

        function fadeFrame(obj, c, t)
            obj.applyCam(c, 0, 0.35 * obj.ease(t), 0);
            obj.setFade(min(1, t * 1.2));
        end

        function e = ease(~, t)
            %EASE  Smooth acceleration and deceleration.
            e = t .* t .* (3 - 2 * t);
        end

        function applyCam(obj, c, yawDeg, advance, dz)
            %APPLYCAM  Camera = base pose, yawed and pushed forward.
            f = c.tgt - c.pos;
            fh = [f(1) f(2) 0];
            if norm(fh) < 1e-9, fh = [0 1 0]; end
            fh = fh / norm(fh);
            th = yawDeg * pi / 180;
            R = [cos(th) -sin(th); sin(th) cos(th)];
            fr = R * [f(1); f(2)];            % yaw about z keeps the pitch
            pos = c.pos + advance * fh + [0 0 dz];
            tgt = pos + [fr(1) fr(2) f(3)];
            obj.Ax.CameraPosition = pos;
            obj.Ax.CameraTarget = tgt;
            obj.Ax.CameraViewAngle = c.va;
        end

        function setFade(obj, a)
            %SETFADE  Black quad pinned just in front of the camera.
            %   Drawn nearer than any geometry, so depth sorting puts it in
            %   front of everything.  This is what makes the cut between
            %   rooms invisible.
            a = max(0, min(1, a));
            cp = obj.Ax.CameraPosition;
            ct = obj.Ax.CameraTarget;
            up = obj.Ax.CameraUpVector;
            f = ct - cp;
            if norm(f) < 1e-9, f = [0 1 0]; end
            f = f / norm(f);
            r = cross(f, up);
            if norm(r) < 1e-9, r = [1 0 0]; end
            r = r / norm(r);
            u = cross(r, f);
            d = 0.45;
            hh = d * tand(obj.Ax.CameraViewAngle / 2) * 3.0;
            hw = hh * 2.2;
            ctr = cp + d * f;
            P = [ctr - hw * r - hh * u;
                 ctr + hw * r - hh * u;
                 ctr + hw * r + hh * u;
                 ctr - hw * r + hh * u];
            if isempty(obj.FadeQuad) || ~isvalid(obj.FadeQuad)
                obj.FadeQuad = patch(obj.Ax, 'Vertices', P, 'Faces', [1 2 3 4], ...
                    'FaceColor', [0 0 0], 'EdgeColor', 'none', ...
                    'FaceLighting', 'none', 'Clipping', 'off', 'PickableParts', 'none', ...
                    'HitTest', 'off');
            else
                obj.FadeQuad.Vertices = P;
            end
            obj.FadeQuad.FaceAlpha = a;
            if a > 0.003
                obj.FadeQuad.Visible = 'on';
            else
                obj.FadeQuad.Visible = 'off';
            end
        end

        function show(obj, key)
            %SHOW  Make one room the visible one and take its camera.
            ks = fieldnames(obj.Groups);
            for i = 1:numel(ks)
                on = strcmp(ks{i}, key);
                g = obj.Groups.(ks{i});
                if isvalid(g)
                    if on, g.Visible = 'on'; else, g.Visible = 'off'; end
                end
                obj.setLights(ks{i}, on);
            end
            obj.Current = key;
            L = obj.Limits.(key);
            obj.Ax.XLim = L.x; obj.Ax.YLim = L.y; obj.Ax.ZLim = L.z;
            obj.Ax.Color = obj.Ambient.(key);
            obj.applyCam(obj.Cams.(key), 0, 0, 0);
        end

        function hideAll(obj)
            %HIDEALL  Nothing rendered at all: used while the screen is
            %   black, so no geometry can leak past the cover quad.
            ks = fieldnames(obj.Groups);
            for i = 1:numel(ks)
                g = obj.Groups.(ks{i});
                if isvalid(g), g.Visible = 'off'; end
                obj.setLights(ks{i}, false);
            end
            obj.Current = '';
        end

        function setLights(obj, key, on)
            %SETLIGHTS  Lights do not always follow a group's Visible flag,
            %   so switch them explicitly.
            if ~isfield(obj.Lights, key), return; end
            h = obj.Lights.(key);
            h = h(isvalid(h));
            obj.Lights.(key) = h;      % drop handles deleted with old props
            for i = 1:numel(h)
                if on, h(i).Visible = 'on'; else, h(i).Visible = 'off'; end
            end
        end
    end

    % ===================================================================
    %  Scene specification
    % ===================================================================
    methods (Access = private)

        function S = spec(obj, key)
            %SPEC  Palette, layout and camera for one state.
            if strncmp(key, 'Root_', 5)
                L = key(end);
                side = '';
            else
                p = strsplit(key, '_');     % Out / letter / side
                L = p{2}(1);
                side = p{3};
            end
            li = strfind(obj.Letters, L);
            if isempty(li), li = 1; end

            switch L
                case 'A'
                    S.Family = 'Ember';
                    S.Wall   = [0.60 0.46 0.34];
                    S.Floor  = [0.34 0.25 0.19];
                    S.Trim   = [0.46 0.33 0.24];
                    S.Accent = [0.98 0.45 0.16];
                    S.Glow   = [1.00 0.58 0.24];
                    S.Motif  = 'fire';
                case 'B'
                    S.Family = 'Cistern';
                    S.Wall   = [0.40 0.48 0.56];
                    S.Floor  = [0.20 0.26 0.31];
                    S.Trim   = [0.30 0.38 0.45];
                    S.Accent = [0.30 0.62 0.98];
                    S.Glow   = [0.48 0.78 1.00];
                    S.Motif  = 'water';
                case 'C'
                    S.Family = 'Verdant';
                    S.Wall   = [0.45 0.49 0.38];
                    S.Floor  = [0.26 0.30 0.24];
                    S.Trim   = [0.36 0.40 0.30];
                    S.Accent = [0.45 0.88 0.38];
                    S.Glow   = [0.66 1.00 0.60];
                    S.Motif  = 'moss';
                otherwise
                    S.Family = 'Amethyst';
                    S.Wall   = [0.40 0.34 0.49];
                    S.Floor  = [0.23 0.19 0.29];
                    S.Trim   = [0.31 0.26 0.39];
                    S.Accent = [0.74 0.40 0.98];
                    S.Glow   = [0.86 0.58 1.00];
                    S.Motif  = 'crystal';
            end

            S.Key = key;
            S.Letter = L;
            S.Side = side;
            S.Seed = sum(double(key) .* (1:numel(key))) * 7 + 13;

            if isempty(side)
                % Root state: a long hall.  The subject stands at one end.
                S.Layout = 'hall';
                S.Name   = sprintf('%s Vault', S.Family);
                S.W = 6.6; S.D = 9.5; S.H = 4.8; S.YN = -1.4;
                S.Cam = struct('pos', [0 0 1.62], 'tgt', [0 6.5 1.48], 'va', 56);
                S.GlyphIdx = li;
            elseif strcmpi(side, 'Left')
                % Left outcome: a wide, low colonnade.
                S.Layout = 'gallery';
                S.Name   = sprintf('%s Gallery', S.Family);
                S.Wall   = S.Wall * 0.92 + 0.05;
                S.W = 8.0; S.D = 7.2; S.H = 3.8; S.YN = -1.4;
                S.Cam = struct('pos', [0 0 1.58], 'tgt', [0 5.5 1.42], 'va', 60);
                S.GlyphIdx = 4 + li;
            else
                % Right outcome: a tall, narrow shaft lit from above.
                S.Layout = 'shaft';
                S.Name   = sprintf('%s Spire', S.Family);
                S.Wall   = S.Wall * 0.80;
                S.W = 4.8; S.D = 6.4; S.H = 7.4; S.YN = -1.4;
                S.Cam = struct('pos', [0 0 1.58], 'tgt', [0 5.0 2.30], 'va', 62);
                S.GlyphIdx = 8 + li;
            end
        end

        function ensure(obj, key)
            if isfield(obj.Groups, key) && isvalid(obj.Groups.(key)), return; end
            S = obj.spec(key);
            g = hggroup('Parent', obj.Ax, 'Visible', 'off');
            obj.Groups.(key) = g;
            obj.Lights.(key) = gobjects(0);
            obj.Cams.(key) = S.Cam;
            obj.Limits.(key) = struct( ...
                'x', [-S.W/2 - 0.6, S.W/2 + 0.6], ...
                'y', [S.YN - 0.6, S.D + 0.6], ...
                'z', [-0.4, S.H + 0.6]);
            obj.Ambient.(key) = min(1, S.Wall * 0.10);

            obj.buildRoom(g, S);
            switch S.Layout
                case 'hall',    obj.buildHall(g, S);
                case 'gallery', obj.buildGallery(g, S);
                case 'shaft',   obj.buildShaft(g, S);
            end
            obj.buildMotes(g, S);
            g.Visible = 'off';
            obj.setLights(key, false);
        end
    end

    % ===================================================================
    %  Geometry primitives
    % ===================================================================
    methods (Access = private)

        function h = texQuad(obj, g, P00, P10, P11, P01, img, nu, nv, lit)
            %TEXQUAD  Textured quad, bilinear mesh, row 1 of IMG at v = 0.
            if nargin < 8 || isempty(nu), nu = 8; end
            if nargin < 9 || isempty(nv), nv = 8; end
            if nargin < 10, lit = true; end
            [U, V] = meshgrid(linspace(0, 1, nu), linspace(0, 1, nv));
            X = (1-U).*(1-V)*P00(1) + U.*(1-V)*P10(1) + U.*V*P11(1) + (1-U).*V*P01(1);
            Y = (1-U).*(1-V)*P00(2) + U.*(1-V)*P10(2) + U.*V*P11(2) + (1-U).*V*P01(2);
            Z = (1-U).*(1-V)*P00(3) + U.*(1-V)*P10(3) + U.*V*P11(3) + (1-U).*V*P01(3);
            if lit, fl = 'gouraud'; else, fl = 'none'; end
            h = surface(obj.Ax, X, Y, Z, 'CData', img, ...
                'FaceColor', 'texturemap', 'EdgeColor', 'none', ...
                'FaceLighting', fl, 'AmbientStrength', 0.62, ...
                'DiffuseStrength', 0.55, 'SpecularStrength', 0.06, ...
                'BackFaceLighting', 'reverselit', 'Clipping', 'off', ...
                'PickableParts', 'none', 'HitTest', 'off', 'Parent', g);
        end

        function h = sprite(obj, g, ctr, rvec, uvec, rgb, A)
            %SPRITE  Soft additive quad: glows, shafts, pools of light.
            P00 = ctr - rvec - uvec;
            P10 = ctr + rvec - uvec;
            P11 = ctr + rvec + uvec;
            P01 = ctr - rvec + uvec;
            X = [P00(1) P10(1); P01(1) P11(1)];
            Y = [P00(2) P10(2); P01(2) P11(2)];
            Z = [P00(3) P10(3); P01(3) P11(3)];
            C = cat(3, rgb(1) * ones(size(A)), rgb(2) * ones(size(A)), rgb(3) * ones(size(A)));
            h = surface(obj.Ax, X, Y, Z, 'CData', C, ...
                'FaceColor', 'texturemap', 'EdgeColor', 'none', ...
                'AlphaData', A, 'FaceAlpha', 'texturemap', ...
                'AlphaDataMapping', 'none', 'FaceLighting', 'none', 'Clipping', 'off', ...
                'PickableParts', 'none', 'HitTest', 'off', 'Parent', g);
        end

        function h = billboard(obj, g, S, ctr, w, hgt, rgb, A)
            %BILLBOARD  Sprite turned to face the room's fixed camera.
            d = ctr - S.Cam.pos;
            d(3) = 0;
            if norm(d) < 1e-6, d = [0 1 0]; end
            r = cross([0 0 1], d);
            r = r / norm(r) * (w / 2);
            u = [0 0 hgt / 2];
            h = obj.sprite(g, ctr, r, u, rgb, A);
        end

        function h = boxPatch(obj, g, ctr, sz, rgb, shade)
            %BOXPATCH  Axis aligned box with per face normals.
            if nargin < 6, shade = [1 0.86 0.72 0.72 0.94 0.94]; end
            hx = sz(1)/2; hy = sz(2)/2; hz = sz(3)/2;
            c = ctr;
            F = zeros(6, 4); V = zeros(24, 3); C = zeros(24, 3);
            corners = { ...
                [-hx -hy  hz;  hx -hy  hz;  hx  hy  hz; -hx  hy  hz], ...  top
                [-hx -hy -hz; -hx  hy -hz;  hx  hy -hz;  hx -hy -hz], ...  bottom
                [-hx -hy -hz;  hx -hy -hz;  hx -hy  hz; -hx -hy  hz], ...  near
                [-hx  hy -hz; -hx  hy  hz;  hx  hy  hz;  hx  hy -hz], ...  far
                [-hx -hy -hz; -hx -hy  hz; -hx  hy  hz; -hx  hy -hz], ...  left
                [ hx -hy -hz;  hx  hy -hz;  hx  hy  hz;  hx -hy  hz]};   % right
            for f = 1:6
                idx = (f-1)*4 + (1:4);
                V(idx, :) = corners{f} + c;
                F(f, :) = idx;
                C(idx, :) = repmat(min(1, rgb * shade(f)), 4, 1);
            end
            h = patch(obj.Ax, 'Vertices', V, 'Faces', F, ...
                'FaceVertexCData', C, 'FaceColor', 'flat', ...
                'EdgeColor', 'none', 'FaceLighting', 'flat', ...
                'AmbientStrength', 0.6, 'DiffuseStrength', 0.6, 'Clipping', 'off', ...
                'PickableParts', 'none', 'HitTest', 'off', 'Parent', g);
        end

        function h = tube(obj, g, x, y, z0, z1, profile, radius, img, nSides)
            %TUBE  Vertical body of revolution: columns, urns, pedestals.
            if nargin < 10, nSides = 20; end
            [cx, cy, cz] = cylinder(profile * radius, nSides);
            X = cx + x; Y = cy + y; Z = z0 + cz * (z1 - z0);
            h = surface(obj.Ax, X, Y, Z, 'CData', img, ...
                'FaceColor', 'texturemap', 'EdgeColor', 'none', ...
                'FaceLighting', 'gouraud', 'AmbientStrength', 0.6, ...
                'DiffuseStrength', 0.6, 'SpecularStrength', 0.08, ...
                'BackFaceLighting', 'reverselit', 'Clipping', 'off', ...
                'PickableParts', 'none', 'HitTest', 'off', 'Parent', g);
        end

        function h = orb(obj, g, ctr, r, rgb, emissive)
            %ORB  Small sphere; emissive ones ignore scene lighting.
            [sx, sy, sz] = sphere(12);
            if emissive, fl = 'none'; amb = 1; else, fl = 'gouraud'; amb = 0.55; end
            h = surface(obj.Ax, sx * r + ctr(1), sy * r + ctr(2), sz * r + ctr(3), ...
                'FaceColor', min(1, rgb), 'EdgeColor', 'none', ...
                'FaceLighting', fl, 'AmbientStrength', amb, ...
                'DiffuseStrength', 0.7, 'SpecularStrength', 0.3, 'Clipping', 'off', ...
                'PickableParts', 'none', 'HitTest', 'off', 'Parent', g);
        end

        function addLight(obj, S, pos, colr, style, parent)
            %ADDLIGHT  Light parented into the room (or into a prop group,
            %   so that deleting the prop takes its light with it).
            if nargin < 5 || isempty(style), style = 'local'; end
            if nargin < 6 || isempty(parent), parent = obj.Groups.(S.Key); end
            l = light('Parent', parent, 'Position', pos, ...
                'Color', min(1, colr), 'Style', style);
            obj.Lights.(S.Key)(end+1) = l;
        end
    end

    % ===================================================================
    %  Room construction
    % ===================================================================
    methods (Access = private)

        function buildRoom(obj, g, S)
            %BUILDROOM  Six closed surfaces.  No openings anywhere: the
            %   fork must be invisible, so the room is a sealed box and the
            %   only way out is the button press.
            n = obj.TextureSize;
            W = S.W; D = S.D; H = S.H; YN = S.YN;
            hw = W / 2;

            % --- floor -------------------------------------------------
            fimg = DynaTextures.tiles(n, n, S.Floor, S.Seed, 6, 9);
            fimg = obj.dressSurface(fimg, S, 'floor');
            fimg = DynaTextures.shadeV(fimg, 1.05, 0.42);   % row 1 = near
            obj.texQuad(g, [-hw YN 0], [hw YN 0], [hw D 0], [-hw D 0], fimg, 10, 16);

            % --- ceiling -----------------------------------------------
            cimg = DynaTextures.plaster(n, n, S.Wall * 0.55, S.Seed + 3);
            cimg = DynaTextures.shadeV(cimg, 0.85, 0.35);
            obj.texQuad(g, [-hw YN H], [hw YN H], [hw D H], [-hw D H], cimg, 8, 12);

            % --- side walls --------------------------------------------
            wimg = DynaTextures.stone(n, n, S.Wall, S.Seed + 11, 10, 7);
            wimg = obj.dressSurface(wimg, S, 'wall');
            wl = DynaTextures.shadeV(wimg, 0.55, 0.95);
            wl = DynaTextures.shadeU(wl, 1.0, 0.42);        % col 1 = near
            obj.texQuad(g, [-hw YN 0], [-hw D 0], [-hw D H], [-hw YN H], wl, 16, 10);
            wr = DynaTextures.stone(n, n, S.Wall, S.Seed + 29, 10, 7);
            wr = obj.dressSurface(wr, S, 'wall');
            wr = DynaTextures.shadeV(wr, 0.55, 0.95);
            wr = DynaTextures.shadeU(wr, 1.0, 0.42);
            obj.texQuad(g, [hw YN 0], [hw D 0], [hw D H], [hw YN H], wr, 16, 10);

            % --- far wall ----------------------------------------------
            bimg = DynaTextures.stone(n, n, S.Wall, S.Seed + 47, 9, 6);
            bimg = obj.dressSurface(bimg, S, 'wall');
            bimg = DynaTextures.shadeV(bimg, 0.42, 0.72);
            bimg = DynaTextures.vignette(bimg, 0.45);
            obj.texQuad(g, [-hw D 0], [hw D 0], [hw D H], [-hw D H], bimg, 12, 10);

            % --- wall behind the subject -------------------------------
            nimg = DynaTextures.stone(n, n, S.Wall * 0.9, S.Seed + 61, 9, 6);
            nimg = DynaTextures.shadeV(nimg, 0.35, 0.6);
            obj.texQuad(g, [hw YN 0], [-hw YN 0], [-hw YN H], [hw YN H], nimg, 10, 8);

            % Fill light so nothing is pure black, plus a key light from
            % above and behind the subject.
            obj.addLight(S, [0 -6 6], min(1, S.Wall * 0.55 + 0.10), 'infinite');
            obj.addLight(S, [0 D * 0.35 H * 0.85], min(1, S.Glow * 0.35), 'local');
        end

        function img = dressSurface(obj, img, S, kind)
            %DRESSSURFACE  Motif specific weathering.
            switch S.Motif
                case 'moss'
                    if strcmp(kind, 'wall')
                        img = DynaTextures.mossOverlay(img, S.Seed, [0.20 0.42 0.18], 0.75, 0.5);
                    else
                        img = DynaTextures.mossOverlay(img, S.Seed + 9, [0.18 0.36 0.16], 0.55, 2.0);
                    end
                case 'water'
                    if strcmp(kind, 'floor')
                        img = DynaTextures.waterOverlay(img, S.Seed, [0.35 0.60 0.85], 0.30);
                    else
                        img = DynaTextures.mossOverlay(img, S.Seed + 5, [0.16 0.26 0.30], 0.45, 0.35);
                    end
                case 'crystal'
                    img = DynaTextures.veinOverlay(img, S.Seed, S.Accent * 0.55, 0.45);
                case 'fire'
                    if strcmp(kind, 'wall')
                        img = DynaTextures.veinOverlay(img, S.Seed + 2, [0.12 0.06 0.03], 0.35);
                    end
            end
        end

        function buildHall(obj, g, S)
            %BUILDHALL  Root state: colonnaded hall with a runner, wall
            %   lights and the state emblem on the far wall.
            n = obj.TextureSize;
            W = S.W; D = S.D; H = S.H; hw = W / 2;

            % Runner down the centre of the floor, just above the tiles.
            rimg = DynaTextures.cloth(n, n, S.Accent * 0.45, S.Accent * 0.75, S.Seed + 71);
            rimg = DynaTextures.shadeV(rimg, 1.0, 0.40);
            obj.texQuad(g, [-1.1 -1.0 0.012], [1.1 -1.0 0.012], ...
                           [1.1 D-0.6 0.012], [-1.1 D-0.6 0.012], rimg, 4, 12);

            % Colonnade.
            cimg = DynaTextures.stone(96, 96, S.Trim * 1.15, S.Seed + 83, 14, 3);
            prof = [1.10 1.00 0.97 0.95 0.94 0.95 0.99 1.08];
            for y = [1.6, 4.4, 7.2]
                for sx = [-1 1]
                    x = sx * (hw - 0.62);
                    obj.boxPatch(g, [x y 0.11], [0.86 0.86 0.22], S.Trim * 1.1);
                    obj.tube(g, x, y, 0.22, H - 0.55, prof, 0.30, cimg);
                    obj.boxPatch(g, [x y H - 0.42], [0.90 0.90 0.26], S.Trim * 1.2);
                end
            end

            % Wall lights between the columns.
            for y = [3.0, 6.0]
                for sx = [-1 1]
                    obj.buildSconce(g, S, sx * (hw - 0.22), y, 2.15, sx);
                end
            end

            % Cornice and the emblem above the far wall dais.
            obj.boxPatch(g, [0 D - 0.06 H - 0.30], [W 0.12 0.30], S.Trim * 1.25);
            obj.boxPatch(g, [0 D - 0.75 0.10], [3.6 1.5 0.20], S.Trim * 1.05);
            obj.buildEmblem(g, S, [0 D - 0.05 2.55], 2.1);
            obj.buildMotifProps(g, S);
        end

        function buildGallery(obj, g, S)
            %BUILDGALLERY  Left outcome: wide, low, four bays a side, the
            %   reward pedestal on a low plinth at the centre.
            n = obj.TextureSize;
            W = S.W; D = S.D; H = S.H; hw = W / 2;

            cimg = DynaTextures.stone(96, 96, S.Trim * 1.2, S.Seed + 33, 10, 3);
            prof = [1.14 1.02 1.00 1.00 1.02 1.14];
            for y = [0.9, 2.6, 4.3, 6.0]
                for sx = [-1 1]
                    x = sx * (hw - 0.55);
                    obj.boxPatch(g, [x y 0.09], [0.80 0.80 0.18], S.Trim * 1.1);
                    obj.tube(g, x, y, 0.18, H - 0.45, prof, 0.26, cimg);
                    obj.boxPatch(g, [x y H - 0.34], [0.84 0.84 0.22], S.Trim * 1.2);
                    % Low arch spanning each bay reads as depth, not exit.
                    obj.boxPatch(g, [sx * (hw - 0.30) y H - 0.10], [0.55 0.70 0.20], S.Trim);
                end
            end

            rimg = DynaTextures.cloth(n, n, S.Accent * 0.40, S.Accent * 0.70, S.Seed + 51);
            rimg = DynaTextures.shadeV(rimg, 1.0, 0.45);
            obj.texQuad(g, [-1.5 -1.0 0.012], [1.5 -1.0 0.012], ...
                           [1.5 D-0.5 0.012], [-1.5 D-0.5 0.012], rimg, 4, 10);

            obj.boxPatch(g, [0 D - 0.06 H - 0.26], [W 0.12 0.26], S.Trim * 1.25);
            obj.buildEmblem(g, S, [0 D - 0.05 2.20], 1.7);
            for sx = [-1 1]
                obj.buildSconce(g, S, sx * (hw - 0.22), 3.4, 2.05, sx);
            end
            obj.buildPedestal(g, S, [0 4.2 0], 0.62, 0.95);
            obj.buildMotifProps(g, S);
        end

        function buildShaft(obj, g, S)
            %BUILDSHAFT  Right outcome: tall and narrow, lit by a shaft
            %   from the ceiling that lands on the reward.
            n = obj.TextureSize;
            W = S.W; D = S.D; H = S.H; hw = W / 2;

            % Stacked string courses give the height something to read on.
            for z = 1.9:1.9:(H - 1.0)
                obj.boxPatch(g, [0 D - 0.08 z], [W 0.16 0.14], S.Trim * 1.15);
                for sx = [-1 1]
                    obj.boxPatch(g, [sx * (hw - 0.08) D/2 z], [0.16 D 0.14], S.Trim * 1.05);
                end
            end

            % The shaft of light itself: a soft quad plus a pool on the floor.
            A = DynaTextures.beamAlpha(96, 96, 0.42);
            obj.sprite(g, [0 4.0 H/2], [1.25 0 0], [0 0 H/2], min(1, S.Glow * 0.9 + 0.1), A);
            obj.sprite(g, [0 4.0 H/2], [0 1.25 0], [0 0 H/2], min(1, S.Glow * 0.9 + 0.1), A * 0.7);
            P = DynaTextures.glowAlpha(96, 1.9, 0.55);
            obj.sprite(g, [0 4.0 0.02], [1.7 0 0], [0 1.7 0], min(1, S.Glow), P);
            obj.addLight(S, [0 4.0 H - 0.4], min(1, S.Glow * 0.9), 'local');

            % A monolith at the far end carries the emblem.
            obj.boxPatch(g, [0 D - 0.85 1.35], [1.7 0.45 2.7], S.Trim * 1.15);
            obj.buildEmblem(g, S, [0 D - 1.07 1.75], 1.25);

            for sx = [-1 1]
                obj.buildSconce(g, S, sx * (hw - 0.22), 2.0, 2.4, sx);
            end
            obj.buildPedestal(g, S, [0 4.0 0], 0.55, 1.05);
            obj.buildMotifProps(g, S);
        end

        function buildSconce(obj, g, S, x, y, z, sx)
            %BUILDSCONCE  Wall light: bracket, flame body, glow, pool of
            %   light on the wall, and a real light object.
            obj.boxPatch(g, [x - sx * 0.10 y z - 0.28], [0.22 0.34 0.10], S.Trim * 1.2);
            obj.orb(g, [x - sx * 0.16 y z - 0.12], 0.10, S.Trim * 1.1, false);
            obj.orb(g, [x - sx * 0.16 y z], 0.085, min(1, S.Glow + 0.25), true);

            A = DynaTextures.glowAlpha(64, 2.4, 0.85);
            obj.billboard(g, S, [x - sx * 0.16, y, z + 0.02], 0.95, 0.95, min(1, S.Glow), A);

            % Light pooling on the wall behind the sconce.
            Aw = DynaTextures.glowAlpha(64, 2.0, 0.40);
            obj.sprite(g, [x - sx * 0.02, y, z + 0.15], [0 1.5 0], [0 0 1.7], ...
                min(1, S.Glow * 0.85), Aw);

            obj.addLight(S, [x - sx * 0.5, y, z], min(1, S.Glow * 0.75), 'local');
        end

        function buildEmblem(obj, g, S, ctr, sz)
            %BUILDEMBLEM  The state's signature mark, carved and lit.
            A = DynaTextures.glyph(256, S.GlyphIdx);
            halo = DynaTextures.glowAlpha(96, 2.6, 0.32);
            obj.sprite(g, ctr - [0 0.005 0], [sz * 0.85 0 0], [0 0 sz * 0.85], ...
                min(1, S.Glow), halo);
            obj.sprite(g, ctr - [0 0.02 0], [sz/2 0 0], [0 0 sz/2], ...
                min(1, S.Accent * 0.95 + 0.05), A);
        end

        function buildPedestal(obj, g, S, base, r, h)
            %BUILDPEDESTAL  Plinth the reward sits on.
            x = base(1); y = base(2);
            pimg = DynaTextures.stone(96, 96, S.Trim * 1.25, S.Seed + 121, 8, 3);
            obj.boxPatch(g, [x y 0.07], [r * 2.6 r * 2.6 0.14], S.Trim * 1.15);
            obj.tube(g, x, y, 0.14, h - 0.10, [1.0 0.86 0.82 0.82 0.86 1.0], r, pimg);
            obj.boxPatch(g, [x y h - 0.05], [r * 2.3 r * 2.3 0.10], S.Trim * 1.3);
        end

        function buildMotifProps(obj, g, S)
            %BUILDMOTIFPROPS  What makes each family feel like a place.
            W = S.W; D = S.D; H = S.H; hw = W / 2;
            rs = RandStream('threefry', 'Seed', mod(S.Seed, 2^31 - 1));
            switch S.Motif
                case 'fire'
                    % Braziers on the floor and hanging banners.
                    for y = [2.2, 5.6]
                        for sx = [-1 1]
                            x = sx * (hw - 1.15);
                            obj.boxPatch(g, [x y 0.08], [0.52 0.52 0.16], S.Trim);
                            obj.tube(g, x, y, 0.16, 0.72, [0.32 0.30 0.55 0.85 1.0], 0.34, ...
                                DynaTextures.stone(64, 64, S.Trim * 1.1, S.Seed + 7, 6, 3));
                            obj.orb(g, [x y 0.80], 0.16, min(1, S.Glow + 0.3), true);
                            A = DynaTextures.glowAlpha(64, 2.0, 0.80);
                            obj.billboard(g, S, [x y 0.92], 1.5, 1.5, min(1, S.Glow), A);
                            obj.addLight(S, [x y 1.1], min(1, S.Glow * 0.55), 'local');
                        end
                    end
                    bimg = DynaTextures.cloth(128, 96, S.Accent * 0.55, S.Accent, S.Seed + 19);
                    for sx = [-1 1]
                        x = sx * (hw - 0.10);
                        obj.texQuad(g, [x 3.7 H-3.0], [x 4.9 H-3.0], ...
                                       [x 4.9 H-0.6], [x 3.7 H-0.6], bimg, 4, 6);
                    end
                case 'water'
                    % A still channel of water down each side, and drips.
                    wimg = DynaTextures.waterOverlay( ...
                        DynaTextures.tiles(128, 128, S.Floor * 0.6, S.Seed + 23, 3, 8), ...
                        S.Seed + 31, S.Glow, 0.55);
                    for sx = [-1 1]
                        x = sx * (hw - 0.55);
                        obj.texQuad(g, [x-0.42 -1.0 0.04], [x+0.42 -1.0 0.04], ...
                                       [x+0.42 D-0.4 0.04], [x-0.42 D-0.4 0.04], wimg, 3, 14);
                        obj.boxPatch(g, [x - sx*0.50 D/2 0.10], [0.14 D 0.20], S.Trim * 1.1);
                        obj.boxPatch(g, [x + sx*0.50 D/2 0.10], [0.14 D 0.20], S.Trim * 1.1);
                    end
                    A = DynaTextures.glowAlpha(64, 2.2, 0.25);
                    for k = 1:6
                        y = 0.6 + rand(rs) * (D - 1.6);
                        sx = 1 - 2 * (rand(rs) > 0.5);
                        obj.sprite(g, [sx*(hw-0.55) y 0.05], [0.5 0 0], [0 0.5 0], ...
                            min(1, S.Glow), A);
                    end
                case 'moss'
                    % Vines from the cornice, ferns at the wall feet.
                    for k = 1:26
                        sx = 1 - 2 * (rand(rs) > 0.5);
                        x = sx * (hw - 0.06);
                        y = 0.2 + rand(rs) * (D - 0.8);
                        top = H - 0.3 - rand(rs) * 0.4;
                        len = 0.7 + rand(rs) * 1.6;
                        t = linspace(0, 1, 8);
                        xs = x - sx * (0.05 + 0.10 * t.^2);
                        ys = y + 0.10 * sin(t * 3 + rand(rs) * 6);
                        zs = top - len * t;
                        line(obj.Ax, xs, ys, zs, 'Color', min(1, S.Accent * 0.55), ...
                            'LineWidth', 1.6, 'Clipping', 'off', 'PickableParts', 'none', ...
                            'HitTest', 'off', 'Parent', g);
                    end
                    for k = 1:14
                        sx = 1 - 2 * (rand(rs) > 0.5);
                        x = sx * (hw - 0.25 - rand(rs) * 0.2);
                        y = 0.3 + rand(rs) * (D - 1.0);
                        obj.orb(g, [x y 0.10], 0.12 + rand(rs) * 0.10, ...
                            min(1, S.Accent * 0.4 + [0.02 0.06 0.02]), false);
                    end
                case 'crystal'
                    % Clusters of glowing crystal growing out of the walls.
                    for k = 1:16
                        sx = 1 - 2 * (rand(rs) > 0.5);
                        x = sx * (hw - 0.10);
                        y = 0.4 + rand(rs) * (D - 1.2);
                        z = 0.3 + rand(rs) * (H - 1.2);
                        len = 0.25 + rand(rs) * 0.45;
                        rad = 0.06 + rand(rs) * 0.09;
                        [cx, cy, cz] = cylinder([rad rad*0.6 0], 6);
                        Xc = cz * (-sx * len) + x;
                        Yc = cx + y;
                        Zc = cy + z;
                        surface(obj.Ax, Xc, Yc, Zc, 'FaceColor', min(1, S.Glow * 0.8), ...
                            'EdgeColor', 'none', 'FaceLighting', 'none', ...
                            'FaceAlpha', 0.85, 'AmbientStrength', 1, 'Clipping', 'off', ...
                            'PickableParts', 'none', 'HitTest', 'off', 'Parent', g);
                        if mod(k, 3) == 0
                            obj.addLight(S, [x - sx * 0.4, y, z], min(1, S.Glow * 0.25), 'local');
                        end
                    end
            end
        end

        function buildMotes(obj, g, S)
            %BUILDMOTES  Dust in the air.  Cheap, and it makes the space
            %   feel occupied rather than empty.
            rs = RandStream('threefry', 'Seed', mod(S.Seed + 999, 2^31 - 1));
            nMotes = 90;
            x = (rand(rs, 1, nMotes) - 0.5) * (S.W - 0.4);
            y = rand(rs, 1, nMotes) * (S.D - 0.5);
            z = 0.2 + rand(rs, 1, nMotes) * (S.H - 0.6);
            line(obj.Ax, x, y, z, 'LineStyle', 'none', 'Marker', '.', ...
                'MarkerSize', 3, 'Color', min(1, S.Glow * 0.45 + 0.12), 'Clipping', 'off', ...
                'PickableParts', 'none', 'HitTest', 'off', 'Parent', g);
        end

        function buildReward(obj, rg, S, value, delivered)
            %BUILDREWARD  The payoff, scaled to its magnitude.
            %   Reward size is legible at a glance from the number of motes
            %   and the strength of the glow, so the subject does not have
            %   to read the number to feel the difference.
            switch S.Layout
                case 'gallery', base = [0 4.2 0.95];
                case 'shaft',   base = [0 4.0 1.05];
                otherwise,      base = [0 5.0 1.00];
            end

            if ~delivered || value <= 0
                % Omission: cold ash, no glow, nothing worth approaching.
                ash = [0.30 0.29 0.28];
                obj.orb(rg, base + [0 0 0.06], 0.16, ash, false);
                for k = 1:6
                    a = k * 2.39996;
                    obj.orb(rg, base + [0.12*cos(a) 0.12*sin(a) 0.02], 0.045, ash * 0.8, false);
                end
                obj.addLight(S, base + [0 -0.8 0.9], [0.16 0.17 0.20], 'local', rg);
                return;
            end

            nOrb = max(1, min(24, round(value)));
            rgb = min(1, S.Glow + 0.15);

            % Vessel glow at the base.
            A0 = DynaTextures.glowAlpha(96, 2.2, 0.55);
            obj.billboard(rg, S, base + [0 0 0.10], 1.5, 1.5, min(1, S.Glow), A0);

            % A rising swarm; count and height both track magnitude.
            hMax = 0.28 + 0.030 * min(value, 20);
            for k = 1:nOrb
                a = k * 2.39996;
                rr = 0.10 + 0.20 * sqrt(k / nOrb);
                zz = 0.06 + hMax * (k / nOrb);
                p = base + [rr * cos(a), rr * sin(a) * 0.7, zz];
                obj.orb(rg, p, 0.050, rgb, true);
                Ak = DynaTextures.glowAlpha(48, 2.4, 0.55);
                obj.billboard(rg, S, p, 0.34, 0.34, rgb, Ak);
            end

            % Core, brighter with magnitude, and the light it casts.
            obj.orb(rg, base + [0 0 0.06], 0.10 + 0.004 * min(value, 20), rgb, true);
            obj.addLight(S, base + [0 -0.6 0.7], ...
                min(1, S.Glow * (0.35 + 0.030 * min(value, 20))), 'local', rg);
        end
    end

    % ===================================================================
    %  Preview
    % ===================================================================
    methods (Static)
        function sc = demo()
            %DEMO  Walk through every state without running the task.
            f = uifigure('Name', 'DynaScene preview', 'Color', 'k', ...
                'Position', [60 60 1040 700]);
            ax = uiaxes(f, 'Position', [0 0 1040 700]);
            sc = DynaScene(ax);
            keys = sc.allKeys();
            sc.prebuild(keys, f);
            rewards = [10 4 10 15 5 4 10 4 5 15 10 4];
            for i = 1:numel(keys)
                if ~isvalid(f), return; end
                if strncmp(keys{i}, 'Out_', 4)
                    sc.setReward(keys{i}, rewards(min(i, numel(rewards))));
                end
                sc.enter(keys{i});
                pause(1.1);
                if ~isvalid(f), return; end
                sides = {'Left', 'Right'};
                sc.depart(sides{mod(i, 2) + 1});
            end
            if isvalid(f)
                sc.enter(keys{1});
            end
        end
    end
end
