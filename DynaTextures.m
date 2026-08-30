classdef DynaTextures
%DYNATEXTURES  Procedural texture generation for the DynaReplay scenes.
%
%   Every texture used by the task is synthesised here at run time from
%   noise and analytic patterns.  There are no image files to ship, and
%   nothing outside base MATLAB is used: no Image Processing Toolbox, no
%   Computer Vision Toolbox, no Simulink 3D Animation.  The only functions
%   touched are conv2, interp2, meshgrid and RandStream, all of which are
%   core MATLAB.
%
%   ROW / COLUMN CONVENTION
%   Textures are built in *surface parameter space*: row 1 of the image is
%   mapped onto the first row of the surface's X/Y/Z grid.  DynaScene
%   builds its quads with the parametric v direction increasing upward (or
%   away from the camera, for floors), so row 1 of a wall texture is the
%   BOTTOM of the wall and row 1 of a floor texture is the NEAR edge.  The
%   baked lighting gradients below rely on that.
%
%   RANDOMNESS
%   All randomness is drawn from a private RandStream seeded per texture.
%   The global stream is never touched, so generating graphics cannot
%   perturb the trial randomisation of the experiment.
%
%   See also DYNASCENE, DYNAREPLAYTASK.

    methods (Static)

        % ---------------------------------------------------------------
        %  Low level helpers
        % ---------------------------------------------------------------

        function y = norm01(x)
            %NORM01  Rescale to [0 1], safe for constant input.
            mn = min(x(:)); mx = max(x(:));
            if mx - mn < 1e-12
                y = 0.5 * ones(size(x));
            else
                y = (x - mn) / (mx - mn);
            end
        end

        function B = blur(A, sigma)
            %BLUR  Separable Gaussian blur with replicated edges.
            if sigma <= 0, B = A; return; end
            r = max(1, ceil(2.5 * sigma));
            k = exp(-((-r:r).^2) / (2 * sigma^2));
            k = k / sum(k);
            [m, n] = size(A);
            ri = [ones(1, r), 1:m, m * ones(1, r)];
            ci = [ones(1, r), 1:n, n * ones(1, r)];
            P = A(ri, ci);
            B = conv2(k, k, P, 'same');
            B = B(r+1:end-r, r+1:end-r);
        end

        function N = fbm(m, n, seed, octaves)
            %FBM  Fractal value noise in [0 1], isotropic in pixel units.
            if nargin < 4, octaves = 4; end
            rs = RandStream('threefry', 'Seed', mod(round(seed), 2^31 - 1));
            N = zeros(m, n);
            amp = 1; tot = 0; g = 3;
            for o = 1:octaves
                gm = max(3, round(g));
                gn = max(3, round(g * n / m));
                R = rand(rs, gm, gn);
                [Xq, Yq] = meshgrid(linspace(1, gn, n), linspace(1, gm, m));
                N = N + amp * interp2(R, Xq, Yq, 'linear');
                tot = tot + amp;
                amp = amp * 0.55;
                g = g * 2.1;
            end
            N = DynaTextures.blur(N / tot, 0.6);
            N = DynaTextures.norm01(N);
        end

        function img = colorize(lum, rgb)
            %COLORIZE  Luminance map -> truecolor image, clamped to [0 1].
            img = cat(3, lum * rgb(1), lum * rgb(2), lum * rgb(3));
            img = min(max(img, 0), 1);
        end

        function img = clampimg(img)
            img = min(max(img, 0), 1);
        end

        function img = shadeV(img, botFactor, topFactor)
            %SHADEV  Bake a vertical brightness ramp (row 1 = bottom).
            m = size(img, 1);
            g = linspace(botFactor, topFactor, m).';
            img = DynaTextures.clampimg(img .* g);
        end

        function img = shadeU(img, nearFactor, farFactor)
            %SHADEU  Bake a horizontal brightness ramp (col 1 = near).
            n = size(img, 2);
            g = linspace(nearFactor, farFactor, n);
            img = DynaTextures.clampimg(img .* g);
        end

        function img = vignette(img, strength)
            %VIGNETTE  Darken the border of a texture; fakes contact shadow.
            [m, n, ~] = size(img);
            [U, V] = meshgrid(linspace(-1, 1, n), linspace(-1, 1, m));
            d = max(abs(U), abs(V));
            f = 1 - strength * max(0, d - 0.55) / 0.45;
            img = DynaTextures.clampimg(img .* f);
        end

        % ---------------------------------------------------------------
        %  Surface materials
        % ---------------------------------------------------------------

        function img = stone(m, n, base, seed, courses, blocks)
            %STONE  Coursed ashlar blocks with mortar joints and grain.
            if nargin < 5 || isempty(courses), courses = 9; end
            if nargin < 6 || isempty(blocks),  blocks  = 6; end

            [U, V] = meshgrid(linspace(0, 1, n), linspace(0, 1, m));
            course = floor(V * courses);
            offset = mod(course, 2) * 0.5;              % running bond
            bu = mod(U * blocks + offset, 1);
            bv = mod(V * courses, 1);

            jw = 0.035; jh = 0.055;
            mortar = (bu < jw) | (bu > 1 - jw) | (bv < jh) | (bv > 1 - jh);

            rs = RandStream('threefry', 'Seed', mod(round(seed), 2^31 - 1));
            J = rand(rs, courses + 2, blocks + 2);
            bi = min(max(course + 1, 1), courses + 2);
            bj = min(max(floor(U * blocks + offset) + 1, 1), blocks + 2);
            jitter = J(sub2ind(size(J), bi, bj));

            grain = DynaTextures.fbm(m, n, seed + 17, 4);
            fine  = DynaTextures.fbm(m, n, seed + 91, 2);

            lum = 0.82 + 0.30 * (jitter - 0.5) + 0.16 * (grain - 0.5) + 0.06 * (fine - 0.5);

            % Chamfered highlight along the top of each block, shadow below.
            lum = lum + 0.10 * exp(-((1 - bv) / 0.09).^2);
            lum = lum - 0.12 * exp(-(bv / 0.09).^2);
            lum(mortar) = lum(mortar) * 0.52;

            img = DynaTextures.colorize(lum, base);
        end

        function img = tiles(m, n, base, seed, nx, ny)
            %TILES  Flagstone floor: large slabs, worn centres, dark joints.
            if nargin < 5 || isempty(nx), nx = 6; end
            if nargin < 6 || isempty(ny), ny = 8; end

            [U, V] = meshgrid(linspace(0, 1, n), linspace(0, 1, m));
            tu = mod(U * nx, 1); tv = mod(V * ny, 1);
            joint = (tu < 0.04) | (tu > 0.96) | (tv < 0.035) | (tv > 0.965);

            rs = RandStream('threefry', 'Seed', mod(round(seed), 2^31 - 1));
            J = rand(rs, ny + 2, nx + 2);
            bi = min(max(floor(V * ny) + 1, 1), ny + 2);
            bj = min(max(floor(U * nx) + 1, 1), nx + 2);
            jitter = J(sub2ind(size(J), bi, bj));

            grain = DynaTextures.fbm(m, n, seed + 5, 4);
            wear  = 1 - 0.18 * exp(-(((tu - 0.5).^2 + (tv - 0.5).^2) / 0.09));

            lum = 0.80 + 0.22 * (jitter - 0.5) + 0.20 * (grain - 0.5);
            lum = lum .* wear;
            lum(joint) = lum(joint) * 0.45;

            img = DynaTextures.colorize(lum, base);
        end

        function img = plaster(m, n, base, seed)
            %PLASTER  Soft, mostly featureless surface for ceilings.
            g1 = DynaTextures.fbm(m, n, seed, 3);
            g2 = DynaTextures.fbm(m, n, seed + 43, 5);
            lum = 0.86 + 0.20 * (g1 - 0.5) + 0.10 * (g2 - 0.5);
            img = DynaTextures.colorize(lum, base);
        end

        function img = cloth(m, n, base, accent, seed)
            %CLOTH  Hanging banner: woven weave, a border, a centre stripe.
            [U, V] = meshgrid(linspace(0, 1, n), linspace(0, 1, m));
            weave = 0.5 + 0.5 * (0.5 * sin(V * m * pi * 0.9) + 0.5 * sin(U * n * pi * 0.9));
            grain = DynaTextures.fbm(m, n, seed, 3);
            lum = 0.86 + 0.10 * (weave - 0.5) + 0.16 * (grain - 0.5);

            img = DynaTextures.colorize(lum, base);
            stripe = abs(U - 0.5) < 0.10;
            border = (abs(U - 0.5) > 0.40) & (abs(U - 0.5) < 0.45);
            mask = stripe | border;
            acc = DynaTextures.colorize(lum, accent);
            for c = 1:3
                ch = img(:, :, c); ac = acc(:, :, c);
                ch(mask) = ac(mask);
                img(:, :, c) = ch;
            end
            % Fold shading: the banner hangs, so it is darker at the folds.
            fold = 0.92 + 0.08 * cos(U * 2 * pi * 5);
            img = DynaTextures.clampimg(img .* fold);
        end

        function img = mossOverlay(img, seed, mossRGB, amount, footRatio)
            %MOSSOVERLAY  Blend growth in, weighted toward the floor.
            if nargin < 5, footRatio = 0.55; end
            [m, n, ~] = size(img);
            patches = DynaTextures.fbm(m, n, seed + 313, 4);
            v = linspace(0, 1, m).';
            foot = exp(-(v / footRatio).^2);
            w = amount * DynaTextures.norm01(patches - 0.45) .* (0.35 + 0.65 * foot);
            w = min(max(w, 0), 1);
            shade = 0.75 + 0.5 * patches;
            for c = 1:3
                img(:, :, c) = (1 - w) .* img(:, :, c) + w .* (mossRGB(c) * shade);
            end
            img = DynaTextures.clampimg(img);
        end

        function img = veinOverlay(img, seed, rgb, amount)
            %VEINOVERLAY  Thin glowing mineral veins through a surface.
            [m, n, ~] = size(img);
            f = DynaTextures.fbm(m, n, seed + 777, 3);
            v = abs(f - 0.5);
            w = amount * exp(-(v / 0.035).^2);
            for c = 1:3
                img(:, :, c) = img(:, :, c) + w * rgb(c);
            end
            img = DynaTextures.clampimg(img);
        end

        function img = waterOverlay(img, seed, rgb, amount)
            %WATEROVERLAY  Caustic ripple highlights for wet surfaces.
            [m, n, ~] = size(img);
            [U, V] = meshgrid(linspace(0, 1, n), linspace(0, 1, m));
            f = DynaTextures.fbm(m, n, seed + 202, 3);
            c1 = sin(12 * pi * (U + 0.25 * f)) .* sin(9 * pi * (V + 0.25 * f));
            w = amount * max(0, c1).^3;
            for c = 1:3
                img(:, :, c) = img(:, :, c) * 0.85 + w * rgb(c);
            end
            img = DynaTextures.clampimg(img);
        end

        % ---------------------------------------------------------------
        %  Alpha maps (used with FaceAlpha = 'texturemap')
        % ---------------------------------------------------------------

        function A = glowAlpha(m, power, coreAlpha)
            %GLOWALPHA  Radial falloff for billboard glow sprites.
            if nargin < 2, power = 2.2; end
            if nargin < 3, coreAlpha = 1; end
            [X, Y] = meshgrid(linspace(-1, 1, m));
            R = min(1, hypot(X, Y));
            A = coreAlpha * (1 - R).^power;
        end

        function A = beamAlpha(m, n, topAlpha)
            %BEAMALPHA  Volumetric-looking light shaft: bright at the top,
            %   feathered at the sides, fading out toward the floor.
            [U, V] = meshgrid(linspace(0, 1, n), linspace(0, 1, m));
            side = exp(-((U - 0.5) / 0.30).^2);
            drop = (1 - V).^1.6;          % row 1 = bottom of the shaft
            A = topAlpha * side .* (0.15 + 0.85 * (1 - drop));
            A = flipud(A);
        end

        function A = glyph(m, idx)
            %GLYPH  A distinct emblem per state, drawn analytically.
            %   Twelve variants: four polygon orders crossed with three
            %   decorations.  Emblems carry state identity without text.
            [X, Y] = meshgrid(linspace(-1, 1, m));
            R = hypot(X, Y); T = atan2(Y, X);

            sides = 3 + mod(idx - 1, 4);          % 3,4,5,6
            style = floor(mod(idx - 1, 12) / 4);  % 0,1,2

            a = 2 * pi / sides;
            rp = cos(pi / sides) ./ cos(mod(T + pi / sides, a) - pi / sides);
            Rp = R ./ max(rp, 1e-6);

            band = @(x, lo, hi) double(x > lo & x < hi);

            A = band(Rp, 0.62, 0.80);             % polygon outline
            A = A + 0.9 * band(R, 0.92, 0.99);    % outer circle
            switch style
                case 0
                    A = A + band(R, 0, 0.16);                       % centre dot
                case 1
                    A = A + 0.9 * band(R, 0.30, 0.38);              % inner ring
                case 2
                    rays = double(mod(T + pi, a) < a * 0.16);
                    A = A + 0.85 * rays .* band(R, 0.24, 0.56);     % rays
            end
            A = min(1, A);
            A = DynaTextures.blur(A, m / 140);
            A = DynaTextures.norm01(A);
        end
    end
end
