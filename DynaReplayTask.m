classdef DynaReplayTask < handle
    % DYNAREPLAYTASK - Dyna replay sandbox with a first-person 3D world.
    % File MUST be saved as "DynaReplayTask.m".
    %
    % The experimenter half of the window is unchanged: phase, drop-in vs
    % free navigation, reward determinism, need skew and the RPE / gain
    % manipulations all behave exactly as before, and the exported table is
    % the same one FitDynaReplay expects (plus a reaction time column).
    %
    % The subject half is now a rendered place rather than a text label.
    % Each MDP state is a room with its own architecture, palette, lighting
    % and emblem, drawn in perspective from standing eye height.  Crucially
    % the rooms are sealed: there are no doors, corridors, or forks visible
    % anywhere in the scene.  The subject can only leave by pressing LEFT or
    % RIGHT, and the transition is animated as a turn plus a few steps into
    % darkness.  So the branching structure has to be learned from
    % experience; it can never be read off the display.
    %
    % Graphics are base MATLAB only - no toolboxes and no image files.  See
    % DynaScene (geometry, camera, transitions) and DynaTextures (procedural
    % materials).  Preview the environments on their own with DynaScene.demo.

    properties
        % UI Containers
        UIFigure
        SetupPanel
        TaskPanel

        % Setup Controls
        PhaseDropdown
        cb_DropIn
        cb_FreeNav
        cb_Deterministic
        cb_Stochastic
        StochasticSpinner

        cb_Need
        NeedProbField
        cb_PosRPE
        cb_NegRPE

        cb_ShowLabels
        cb_FastMode

        StartButton
        ExportButton
        PresentButton
        DesignSummaryLabel
        StatusLabel

        % Task UI Controls
        SceneAxes
        Scene
        PlaceLabel
        TrialLabel
        PromptLabel
        MessageLabel
        LeftButton
        RightButton
        OutcomeLabel
        NextTrialButton

        % Runtime Task Variables
        CurrentPhase = 1;
        TrialCount = 0;
        DataLog = [];
        IsWaitingForChoice = false;
        IsWaitingForNext = false;
        RevalQueue = [];
        Presenting = false;
        ChoiceOnset = [];

        % MDP Parameters
        NumRoots = 2;
        StateProbs = [];
        RootColors = [
            0.85, 0.15, 0.15;  % A (Red)
            0.15, 0.35, 0.85;  % B (Blue)
            0.15, 0.70, 0.20;  % C (Green)
            0.60, 0.15, 0.65   % D (Purple)
        ];
        RootNames = {'Root A', 'Root B', 'Root C', 'Root D'};
        P1_Rewards = dictionary();
        P2_Rewards = dictionary();

        % Current Trial
        CurrentRootIndex = 1;
        CurrentAction = '';
        CurrentOutcome = '';
        CurrentReward = 0;
    end

    methods
        function obj = DynaReplayTask()
            obj.buildGUI();
            obj.updateMDP();
        end

        function buildGUI(obj)
            obj.UIFigure = uifigure('Name', 'Dyna Replay Task', ...
                'Position', [40, 40, 1280, 790], ...
                'Color', [0.10 0.10 0.12], ...
                'Visible', 'on', ...
                'AutoResizeChildren', 'off', ...
                'KeyPressFcn', @(src, event) obj.handleKeyPress(event), ...
                'SizeChangedFcn', @(src, event) obj.layout());

            %% SETUP PANEL
            obj.SetupPanel = uipanel(obj.UIFigure, 'Title', 'Experiment Parameters', ...
                'AutoResizeChildren', 'off', ...
                'Position', [15, 185, 380, 590]);

            y = 530;
            uilabel(obj.SetupPanel, 'Text', 'Current Phase:', 'Position', [10, y, 90, 22]);
            obj.PhaseDropdown = uidropdown(obj.SetupPanel, ...
                'Items', {'Phase 1: Familiarization', 'Phase 2: Revaluation', 'Phase 3: Test'}, ...
                'Position', [100, y, 260, 22], ...
                'ValueChangedFcn', @(src,event) obj.phaseChanged());

            % Phase 2 Mode (Mutually Exclusive)
            y = y - 40;
            uilabel(obj.SetupPanel, 'Text', 'Phase 2 Mode:', 'FontWeight', 'bold', 'Position', [10, y, 200, 22]);
            y = y - 25;
            obj.cb_DropIn = uicheckbox(obj.SetupPanel, 'Text', 'Isolated Drop-in (Trap Offline)', ...
                'Position', [10, y, 200, 22], 'Value', true, ...
                'ValueChangedFcn', @(src,event) obj.handleExclusions('DropIn'));
            obj.cb_FreeNav = uicheckbox(obj.SetupPanel, 'Text', 'Free Navigation', ...
                'Position', [220, y, 150, 22], 'Value', false, 'Enable', 'off', ...
                'ValueChangedFcn', @(src,event) obj.handleExclusions('FreeNav'));

            % Reward Delivery (Mutually Exclusive)
            y = y - 40;
            uilabel(obj.SetupPanel, 'Text', 'Reward Delivery:', 'FontWeight', 'bold', 'Position', [10, y, 200, 22]);
            y = y - 25;
            obj.cb_Deterministic = uicheckbox(obj.SetupPanel, 'Text', 'Deterministic (100%)', ...
                'Position', [10, y, 150, 22], 'Value', true, ...
                'ValueChangedFcn', @(src,event) obj.handleExclusions('Deterministic'));
            obj.cb_Stochastic = uicheckbox(obj.SetupPanel, 'Text', 'Stochastic:', ...
                'Position', [170, y, 90, 22], 'Value', false, 'Enable', 'off', ...
                'ValueChangedFcn', @(src,event) obj.handleExclusions('Stochastic'));
            obj.StochasticSpinner = uispinner(obj.SetupPanel, 'Limits', [0, 100], 'Value', 80, ...
                'Position', [260, y, 60, 22], 'Enable', 'off');
            uilabel(obj.SetupPanel, 'Text', '%', 'Position', [325, y, 20, 22]);

            % Theoretical Manipulations
            y = y - 40;
            uilabel(obj.SetupPanel, 'Text', 'Theoretical Variables (Auto-scales MDP):', 'FontWeight', 'bold', 'Position', [10, y, 300, 22]);
            y = y - 25;
            obj.cb_Need = uicheckbox(obj.SetupPanel, 'Text', 'Skew Need to:', ...
                'Position', [10, y, 105, 22], 'Value', true, ...
                'ValueChangedFcn', @(src,event) obj.handleExclusions('Need'));
            obj.NeedProbField = uieditfield(obj.SetupPanel, 'numeric', 'Value', 80, ...
                'Limits', [50, 100], 'Position', [115, y, 50, 22], ...
                'ValueChangedFcn', @(src,event) obj.updateMDP());
            uilabel(obj.SetupPanel, 'Text', '%', 'Position', [170, y, 20, 22]);

            y = y - 25;
            obj.cb_PosRPE = uicheckbox(obj.SetupPanel, 'Text', 'Include Positive RPE (+d) [High Gain Flip]', ...
                'Position', [10, y, 300, 22], 'Value', true, ...
                'ValueChangedFcn', @(src,event) obj.updateMDP());
            y = y - 25;
            obj.cb_NegRPE = uicheckbox(obj.SetupPanel, 'Text', 'Include Negative RPE (-d) [Zero Gain No-Flip]', ...
                'Position', [10, y, 300, 22], 'Value', false, ...
                'ValueChangedFcn', @(src,event) obj.updateMDP());

            % Display options.  Labels are OFF by default: the room itself
            % is meant to be the state cue, and a printed state name would
            % hand the subject the structure the task is trying to measure.
            y = y - 30;
            uilabel(obj.SetupPanel, 'Text', 'Display:', 'FontWeight', 'bold', 'Position', [10, y, 200, 22]);
            y = y - 25;
            obj.cb_ShowLabels = uicheckbox(obj.SetupPanel, 'Text', 'Show state names (debug)', ...
                'Position', [10, y, 180, 22], 'Value', false, ...
                'ValueChangedFcn', @(src,event) obj.refreshHUD());
            obj.cb_FastMode = uicheckbox(obj.SetupPanel, 'Text', 'Instant cuts', ...
                'Position', [200, y, 160, 22], 'Value', false, ...
                'ValueChangedFcn', @(src,event) obj.applySceneOptions());

            % Summary Panel
            y = y - 115;
            obj.DesignSummaryLabel = uitextarea(obj.SetupPanel, ...
                'Position', [10, y, 350, 105], 'Editable', 'off', 'FontSize', 11);

            y = y - 50;
            obj.StartButton = uibutton(obj.SetupPanel, 'Text', 'Start / Apply Block', ...
                'Position', [10, y, 170, 40], 'ButtonPushedFcn', @(src,event) obj.startBlock());

            obj.ExportButton = uibutton(obj.SetupPanel, 'Text', 'Export Data', ...
                'Position', [190, y, 170, 40], 'ButtonPushedFcn', @(src,event) obj.exportData());

            y = y - 34;
            obj.PresentButton = uibutton(obj.SetupPanel, 'Text', 'Presentation mode (P)', ...
                'Position', [10, y, 350, 28], ...
                'ButtonPushedFcn', @(src,event) obj.togglePresentation());

            obj.StatusLabel = uilabel(obj.SetupPanel, 'Text', 'Idle.', ...
                'Position', [10, 8, 350, 34], 'FontSize', 11, ...
                'FontColor', [0.25 0.25 0.30], 'WordWrap', 'on', ...
                'VerticalAlignment', 'top');

            %% SUBJECT VIEW
            obj.TaskPanel = uipanel(obj.UIFigure, ...
                'BackgroundColor', [0.02 0.02 0.03], ...
                'BorderType', 'none', 'AutoResizeChildren', 'off', ...
                'Position', [410, 15, 855, 760]);

            % The axes is created first so that every HUD component below
            % is stacked on top of the rendered world.
            obj.SceneAxes = uiaxes(obj.TaskPanel, 'Position', [0 0 855 760]);
            obj.Scene = DynaScene(obj.SceneAxes);

            obj.MessageLabel = uilabel(obj.TaskPanel, ...
                'Text', 'Press "Start / Apply Block" to begin', ...
                'FontSize', 22, 'FontColor', [0.72 0.74 0.80], ...
                'HorizontalAlignment', 'center', 'Position', [0 380 855 40]);

            obj.PlaceLabel = uilabel(obj.TaskPanel, 'Text', '', ...
                'FontSize', 15, 'FontColor', [0.75 0.78 0.85], ...
                'HorizontalAlignment', 'left', 'Position', [18 720 400 26], ...
                'Visible', 'off');

            obj.TrialLabel = uilabel(obj.TaskPanel, 'Text', '', ...
                'FontSize', 13, 'FontColor', [0.55 0.58 0.66], ...
                'HorizontalAlignment', 'right', 'Position', [435 722 400 22], ...
                'Visible', 'off');

            obj.OutcomeLabel = uilabel(obj.TaskPanel, 'Text', '', ...
                'FontSize', 42, 'FontWeight', 'bold', ...
                'FontColor', [1.00 0.86 0.42], ...
                'HorizontalAlignment', 'center', 'Position', [0 250 855 60]);

            obj.PromptLabel = uilabel(obj.TaskPanel, 'Text', '', ...
                'FontSize', 15, 'FontColor', [0.66 0.70 0.78], ...
                'HorizontalAlignment', 'center', 'Position', [0 148 855 24]);

            obj.LeftButton = uibutton(obj.TaskPanel, 'Text', '<<   LEFT', ...
                'FontSize', 20, 'FontWeight', 'bold', ...
                'FontColor', [0.94 0.95 0.98], ...
                'BackgroundColor', [0.13 0.14 0.19], ...
                'Position', [60, 45, 250, 76], ...
                'ButtonPushedFcn', @(src,event) obj.makeChoice('Left'));

            obj.RightButton = uibutton(obj.TaskPanel, 'Text', 'RIGHT   >>', ...
                'FontSize', 20, 'FontWeight', 'bold', ...
                'FontColor', [0.94 0.95 0.98], ...
                'BackgroundColor', [0.13 0.14 0.19], ...
                'Position', [545, 45, 250, 76], ...
                'ButtonPushedFcn', @(src,event) obj.makeChoice('Right'));

            obj.NextTrialButton = uibutton(obj.TaskPanel, 'Text', 'Continue  (space)', ...
                'FontSize', 16, 'FontColor', [0.94 0.95 0.98], ...
                'BackgroundColor', [0.16 0.17 0.22], ...
                'Position', [348, 55, 200, 52], ...
                'ButtonPushedFcn', @(src,event) obj.setupTrial());

            obj.disableTask();
            obj.layout();
        end

        % ---------------------------------------------------------------
        %  Layout
        % ---------------------------------------------------------------
        function layout(obj)
            % Keep the setup panel pinned top-left at its design size and
            % give every remaining pixel to the world.
            if isempty(obj.UIFigure) || ~isvalid(obj.UIFigure), return; end
            if isempty(obj.NextTrialButton) || ~isvalid(obj.NextTrialButton)
                return;   % resize fired while buildGUI was still running
            end
            fp = obj.UIFigure.Position;
            W = fp(3); H = fp(4);

            if obj.Presenting
                obj.SetupPanel.Visible = 'off';
                px = 0; pw = W; py = 0; ph = H;
            else
                obj.SetupPanel.Visible = 'on';
                obj.SetupPanel.Position = [15, max(5, H - 605), 380, 590];
                px = 405; pw = max(320, W - 420); py = 15; ph = max(320, H - 30);
            end
            obj.TaskPanel.Position = [px, py, pw, ph];
            obj.SceneAxes.Position = [0 0 pw ph];

            % HUD, positioned relative to the current panel size.
            obj.MessageLabel.Position  = [0, round(ph * 0.52), pw, 40];
            obj.PlaceLabel.Position    = [18, ph - 40, round(pw * 0.6), 26];
            obj.TrialLabel.Position    = [pw - 18 - round(pw * 0.4), ph - 38, round(pw * 0.4), 22];
            obj.OutcomeLabel.Position  = [0, round(ph * 0.34), pw, 60];
            obj.PromptLabel.Position   = [0, 140, pw, 24];

            bw = min(260, round(pw * 0.30));
            obj.LeftButton.Position     = [round(pw * 0.06), 45, bw, 76];
            obj.RightButton.Position    = [pw - round(pw * 0.06) - bw, 45, bw, 76];
            obj.NextTrialButton.Position = [round((pw - 200) / 2), 55, 200, 52];
        end

        function togglePresentation(obj)
            obj.Presenting = ~obj.Presenting;
            obj.layout();
        end

        % ---------------------------------------------------------------
        %  Design controls (unchanged behaviour)
        % ---------------------------------------------------------------
        function handleExclusions(obj, trigger)
            % Mutually gray out incompatible checkboxes
            switch trigger
                case 'DropIn'
                    if obj.cb_DropIn.Value
                        obj.cb_FreeNav.Value = false;
                        obj.cb_FreeNav.Enable = 'off';
                    else
                        obj.cb_FreeNav.Enable = 'on';
                    end
                case 'FreeNav'
                    if obj.cb_FreeNav.Value
                        obj.cb_DropIn.Value = false;
                        obj.cb_DropIn.Enable = 'off';
                    else
                        obj.cb_DropIn.Enable = 'on';
                    end
                case 'Deterministic'
                    if obj.cb_Deterministic.Value
                        obj.cb_Stochastic.Value = false;
                        obj.cb_Stochastic.Enable = 'off';
                        obj.StochasticSpinner.Enable = 'off';
                    else
                        obj.cb_Stochastic.Enable = 'on';
                        obj.StochasticSpinner.Enable = 'on';
                    end
                case 'Stochastic'
                    if obj.cb_Stochastic.Value
                        obj.cb_Deterministic.Value = false;
                        obj.cb_Deterministic.Enable = 'off';
                    else
                        obj.cb_Deterministic.Enable = 'on';
                    end
                case 'Need'
                    if obj.cb_Need.Value
                        obj.NeedProbField.Enable = 'on';
                    else
                        obj.NeedProbField.Enable = 'off';
                    end
                    obj.updateMDP();
            end
        end

        function updateMDP(obj)
            % Auto-scale between 2 Roots and 4 Roots
            if obj.cb_PosRPE.Value && obj.cb_NegRPE.Value
                obj.NumRoots = 4;
            else
                obj.NumRoots = 2;
            end

            % Initialize default base rewards
            obj.P1_Rewards = dictionary( ...
                'Out_A_Left', 10, 'Out_A_Right', 4, ...
                'Out_B_Left', 10, 'Out_B_Right', 4, ...
                'Out_C_Left', 10, 'Out_C_Right', 4, ...
                'Out_D_Left', 10, 'Out_D_Right', 4);

            obj.P2_Rewards = obj.P1_Rewards;

            summary = sprintf('State Space: %d Roots (%d Terminal Outcomes)\n', obj.NumRoots, obj.NumRoots * 2);

            % Apply Need Skew using the numeric field
            if obj.cb_Need.Value
                pHigh = obj.NeedProbField.Value / 100;
                pLow = 1.0 - pHigh;

                if obj.NumRoots == 4
                    obj.StateProbs = [pHigh/2, pHigh/2, pLow/2, pLow/2]; % R1/R2 High, R3/R4 Low
                    summary = [summary sprintf('Need Skew ON: A/B (%.1f%% each), C/D (%.1f%% each)\n', (pHigh/2)*100, (pLow/2)*100)];
                else
                    obj.StateProbs = [pHigh, pLow];
                    summary = [summary sprintf('Need Skew ON: A (%.1f%%), B (%.1f%%)\n', pHigh*100, pLow*100)];
                end
            else
                obj.StateProbs = ones(1, obj.NumRoots) / obj.NumRoots;
                summary = [summary sprintf('Need Skew OFF: Uniform Probability\n')];
            end

            % Apply RPE/Gain Manipulations
            if obj.NumRoots == 4
                obj.P2_Rewards('Out_A_Right') = 15;
                obj.P2_Rewards('Out_C_Right') = 15;
                summary = [summary sprintf('Roots A&C: Right upgraded 4->15 (Pos RPE, High Gain Flip)\n')];

                obj.P2_Rewards('Out_B_Left') = 5;
                obj.P2_Rewards('Out_D_Left') = 5;
                summary = [summary sprintf('Roots B&D: Left degraded 10->5 (Neg RPE, Zero Gain No-Flip)\n')];
            else
                % 2 Root fallback
                if obj.cb_PosRPE.Value
                    obj.P2_Rewards('Out_A_Right') = 15;
                    obj.P2_Rewards('Out_B_Right') = 15;
                    summary = [summary sprintf('Roots A&B: Right upgraded 4->15 (Pos RPE, High Gain Flip)\n')];
                elseif obj.cb_NegRPE.Value
                    obj.P2_Rewards('Out_A_Left') = 5;
                    obj.P2_Rewards('Out_B_Left') = 5;
                    summary = [summary sprintf('Roots A&B: Left degraded 10->5 (Neg RPE, Zero Gain No-Flip)\n')];
                else
                    summary = [summary sprintf('No RPE manipulations active (Control)\n')];
                end
            end

            obj.DesignSummaryLabel.Value = summary;
        end

        function handleKeyPress(obj, event)
            switch lower(event.Key)
                case {'a', 'leftarrow'}
                    if obj.IsWaitingForChoice
                        obj.makeChoice('Left');
                    end
                case {'d', 'rightarrow'}
                    if obj.IsWaitingForChoice
                        obj.makeChoice('Right');
                    end
                case {'space', 'return'}
                    if obj.IsWaitingForNext
                        obj.setupTrial();
                    end
                case 'p'
                    obj.togglePresentation();
            end
        end

        function phaseChanged(obj)
            val = obj.PhaseDropdown.Value;
            if contains(val, 'Phase 1')
                obj.CurrentPhase = 1;
            elseif contains(val, 'Phase 2')
                obj.CurrentPhase = 2;
            else
                obj.CurrentPhase = 3;
            end
        end

        % ---------------------------------------------------------------
        %  Block / trial flow
        % ---------------------------------------------------------------
        function startBlock(obj)
            obj.OutcomeLabel.Text = '';
            obj.MessageLabel.Visible = 'off';
            obj.applySceneOptions();

            % Build every room this block can visit before the first trial.
            % Building lazily would put a variable, state-specific delay on
            % the first visit to each room and contaminate reaction times.
            obj.Scene.prebuild(obj.blockKeys(), obj.UIFigure);

            % Generate Balanced Revaluation Queue for Phase 2 Drop-ins
            if obj.CurrentPhase == 2
                obj.RevalQueue = {};
                for i = 1:obj.NumRoots
                    rChar = obj.RootNames{i}(end);
                    obj.RevalQueue{end+1} = sprintf('Out_%s_Left', rChar);
                    obj.RevalQueue{end+1} = sprintf('Out_%s_Right', rChar);
                end
                obj.RevalQueue = repmat(obj.RevalQueue, 1, 2);
                obj.RevalQueue = obj.RevalQueue(randperm(length(obj.RevalQueue)));
            end

            obj.setupTrial();
        end

        function keys = blockKeys(obj)
            % Only the rooms reachable under the current design.
            keys = {};
            for i = 1:obj.NumRoots
                L = obj.RootNames{i}(end);
                keys{end+1} = sprintf('Root_%s', L);       %#ok<AGROW>
                keys{end+1} = sprintf('Out_%s_Left', L);   %#ok<AGROW>
                keys{end+1} = sprintf('Out_%s_Right', L);  %#ok<AGROW>
            end
        end

        function setupTrial(obj)
            obj.IsWaitingForNext = false;
            obj.TrialCount = obj.TrialCount + 1;
            obj.OutcomeLabel.Text = '';
            obj.MessageLabel.Visible = 'off';
            obj.NextTrialButton.Visible = 'off';

            if obj.CurrentPhase == 2 && obj.cb_DropIn.Value
                if isempty(obj.RevalQueue)
                    obj.Scene.blackout(true);
                    obj.MessageLabel.Text = 'Revaluation complete. Ready for sleep / rest recording.';
                    obj.MessageLabel.Visible = 'on';
                    obj.setStatus('Revaluation complete - queue exhausted.');
                    obj.disableTask();
                    return;
                end

                targetOutcome = obj.RevalQueue{1};
                obj.RevalQueue(1) = [];

                obj.CurrentRootIndex = NaN;
                obj.CurrentAction = 'Forced Exposure';
                obj.CurrentOutcome = targetOutcome;

                obj.LeftButton.Visible = 'off';
                obj.RightButton.Visible = 'off';
                obj.PromptLabel.Text = '';

                % Drop-in: no choice is made, so no root room is ever shown.
                % The subject simply materialises in the outcome room, which
                % is what keeps Q(root, action) un-updated for the offline
                % replay analysis.
                nominal = obj.getOutcomeReward(targetOutcome);
                obj.CurrentReward = obj.resolveReward(nominal);
                obj.Scene.setReward(targetOutcome, obj.CurrentReward);
                obj.Scene.enter(targetOutcome);
                obj.finishTrial();
                return;
            end

            p = obj.StateProbs;
            if obj.CurrentPhase == 1
                p = ones(1, obj.NumRoots) / obj.NumRoots; % Uniform in baseline
            end

            r = rand();
            cumP = cumsum(p);
            obj.CurrentRootIndex = find(r <= cumP, 1, 'first');
            if isempty(obj.CurrentRootIndex)
                obj.CurrentRootIndex = obj.NumRoots;
            end

            rootKey = sprintf('Root_%s', obj.RootNames{obj.CurrentRootIndex}(end));
            obj.Scene.enter(rootKey);

            obj.LeftButton.Visible = 'on';
            obj.LeftButton.Enable = 'on';
            obj.RightButton.Visible = 'on';
            obj.RightButton.Enable = 'on';
            obj.PromptLabel.Text = 'Which way?    A / left arrow      D / right arrow';
            obj.IsWaitingForChoice = true;
            obj.ChoiceOnset = tic;

            obj.refreshHUD();
            obj.setStatus(sprintf('Trial %d | Phase %d | %s (%s)', obj.TrialCount, ...
                obj.CurrentPhase, obj.RootNames{obj.CurrentRootIndex}, ...
                obj.Scene.placeName(rootKey)));
        end

        function makeChoice(obj, choice)
            if ~obj.IsWaitingForChoice, return; end
            obj.IsWaitingForChoice = false;
            if isempty(obj.ChoiceOnset)
                rt = NaN;
            else
                rt = toc(obj.ChoiceOnset);
            end
            obj.ChoiceOnset = [];
            obj.LeftButton.Enable = 'off';
            obj.RightButton.Enable = 'off';
            obj.CurrentAction = choice;

            rootChar = obj.RootNames{obj.CurrentRootIndex}(end);
            obj.CurrentOutcome = sprintf('Out_%s_%s', rootChar, choice);

            nominal = obj.getOutcomeReward(obj.CurrentOutcome);
            obj.CurrentReward = obj.resolveReward(nominal);

            % Leave the room before dressing the destination, so the reward
            % is built while the screen is already black.
            obj.PromptLabel.Text = '';
            obj.LeftButton.Visible = 'off';
            obj.RightButton.Visible = 'off';
            obj.Scene.depart(choice);
            obj.Scene.setReward(obj.CurrentOutcome, obj.CurrentReward);
            obj.Scene.enter(obj.CurrentOutcome);

            obj.finishTrial(rt);
        end

        function reward = getOutcomeReward(obj, outcome)
            if obj.CurrentPhase == 1 || obj.CurrentPhase == 3
                reward = obj.P1_Rewards(outcome);
            else
                reward = obj.P2_Rewards(outcome);
            end
        end

        function delivered = resolveReward(obj, nominal)
            % Stochastic delivery gates the nominal magnitude to zero.
            if obj.cb_Stochastic.Value
                p = obj.StochasticSpinner.Value / 100;
                if rand() > p
                    delivered = 0;
                else
                    delivered = nominal;
                end
            else
                delivered = nominal;
            end
        end

        function finishTrial(obj, rt)
            % Show the payoff, log the trial, wait for the subject.
            if nargin < 2, rt = NaN; end

            if obj.CurrentReward > 0
                obj.OutcomeLabel.FontColor = [1.00 0.86 0.42];
                obj.OutcomeLabel.Text = sprintf('+%d', obj.CurrentReward);
            else
                obj.OutcomeLabel.FontColor = [0.55 0.57 0.62];
                obj.OutcomeLabel.Text = 'nothing';
            end
            obj.NextTrialButton.Visible = 'on';
            obj.IsWaitingForNext = true;

            if isnan(obj.CurrentRootIndex)
                rName = 'Direct Drop-in';
            else
                rName = obj.RootNames{obj.CurrentRootIndex};
            end

            newRow = {obj.TrialCount, obj.CurrentPhase, rName, obj.CurrentAction, ...
                obj.CurrentOutcome, obj.CurrentReward, rt};
            obj.DataLog = [obj.DataLog; newRow];

            obj.refreshHUD();
            obj.setStatus(sprintf('Trial %d | Phase %d | %s -> %s | reward %d%s', ...
                obj.TrialCount, obj.CurrentPhase, rName, obj.CurrentOutcome, ...
                obj.CurrentReward, obj.rtText(rt)));
        end

        function s = rtText(~, rt)
            if isnan(rt)
                s = '';
            else
                s = sprintf(' | RT %.2fs', rt);
            end
        end

        % ---------------------------------------------------------------
        %  Display helpers
        % ---------------------------------------------------------------
        function applySceneOptions(obj)
            obj.Scene.Animate = ~obj.cb_FastMode.Value;
        end

        function refreshHUD(obj)
            % The subject-facing overlay carries no state identity unless
            % the experimenter explicitly turns debug labels on.
            show = obj.cb_ShowLabels.Value;
            if ~show
                obj.PlaceLabel.Visible = 'off';
                obj.TrialLabel.Visible = 'off';
                return;
            end
            key = obj.Scene.Current;
            if isempty(key)
                obj.PlaceLabel.Text = '';
            else
                obj.PlaceLabel.Text = sprintf('%s   [%s]', ...
                    obj.Scene.placeName(key), strrep(key, '_', ' '));
            end
            obj.TrialLabel.Text = sprintf('Trial %d   Phase %d', obj.TrialCount, obj.CurrentPhase);
            obj.PlaceLabel.Visible = 'on';
            obj.TrialLabel.Visible = 'on';
        end

        function setStatus(obj, txt)
            obj.StatusLabel.Text = txt;
        end

        function disableTask(obj)
            obj.LeftButton.Visible = 'off';
            obj.RightButton.Visible = 'off';
            obj.NextTrialButton.Visible = 'off';
            obj.PromptLabel.Text = '';
            obj.IsWaitingForChoice = false;
            obj.IsWaitingForNext = false;
        end

        function exportData(obj)
            if isempty(obj.DataLog)
                uialert(obj.UIFigure, 'No data collected yet.', 'Export Notice');
                return;
            end

            T = cell2table(obj.DataLog, 'VariableNames', ...
                {'Trial', 'Phase', 'RootState', 'Action', 'OutcomeState', 'Reward', 'RT'});
            assignin('base', 'PilotData', T);
            uialert(obj.UIFigure, 'Saved to MATLAB Workspace as variable "PilotData".', 'Export Success');
        end
    end
end
