classdef DynaReplayTask < handle
    % DYNAREPLAYTASK - Flat Checkbox RL Sandbox with Numeric Need Parameter
    % File MUST be saved as "DynaReplayTask.m".
    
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
        
        StartButton
        ExportButton
        DesignSummaryLabel
        
        % Task UI Controls
        StateLabel
        SubStateLabel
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
                'Position', [50, 50, 950, 620], ...
                'Visible', 'on', ...
                'KeyPressFcn', @(src, event) obj.handleKeyPress(event));
            
            %% SETUP PANEL
            obj.SetupPanel = uipanel(obj.UIFigure, 'Title', 'Experiment Parameters', ...
                'Position', [15, 15, 380, 590]);
            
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
            obj.cb_PosRPE = uicheckbox(obj.SetupPanel, 'Text', 'Include Positive RPE (+δ) [High Gain Flip]', ...
                'Position', [10, y, 300, 22], 'Value', true, ...
                'ValueChangedFcn', @(src,event) obj.updateMDP());
            y = y - 25;
            obj.cb_NegRPE = uicheckbox(obj.SetupPanel, 'Text', 'Include Negative RPE (-δ) [Zero Gain No-Flip]', ...
                'Position', [10, y, 300, 22], 'Value', false, ...
                'ValueChangedFcn', @(src,event) obj.updateMDP());
            
            % Summary Panel
            y = y - 110;
            obj.DesignSummaryLabel = uitextarea(obj.SetupPanel, ...
                'Position', [10, y, 350, 100], 'Editable', 'off', 'FontSize', 11);
            
            y = y - 50;
            obj.StartButton = uibutton(obj.SetupPanel, 'Text', 'Start / Apply Block', ...
                'Position', [10, y, 170, 40], 'ButtonPushedFcn', @(src,event) obj.startBlock());
            
            obj.ExportButton = uibutton(obj.SetupPanel, 'Text', 'Export Data', ...
                'Position', [190, y, 170, 40], 'ButtonPushedFcn', @(src,event) obj.exportData());
            
            %% TASK PANEL
            obj.TaskPanel = uipanel(obj.UIFigure, 'Title', 'Subject View', ...
                'Position', [410, 15, 520, 590]);
            
            obj.StateLabel = uilabel(obj.TaskPanel, 'Text', 'Press "Start" to begin', ...
                'FontSize', 34, 'FontWeight', 'bold', 'HorizontalAlignment', 'center', ...
                'Position', [10, 420, 500, 60]);
                
            obj.SubStateLabel = uilabel(obj.TaskPanel, 'Text', '', ...
                'FontSize', 16, 'FontColor', [0.3 0.3 0.3], 'HorizontalAlignment', 'center', ...
                'Position', [10, 380, 500, 30]);
            
            obj.LeftButton = uibutton(obj.TaskPanel, 'Text', 'LEFT', ...
                'FontSize', 16, 'FontWeight', 'bold', ...
                'Position', [50, 240, 170, 70], ...
                'ButtonPushedFcn', @(src,event) obj.makeChoice('Left'));
                
            obj.RightButton = uibutton(obj.TaskPanel, 'Text', 'RIGHT', ...
                'FontSize', 16, 'FontWeight', 'bold', ...
                'Position', [300, 240, 170, 70], ...
                'ButtonPushedFcn', @(src,event) obj.makeChoice('Right'));
            
            obj.OutcomeLabel = uilabel(obj.TaskPanel, 'Text', '', ...
                'FontSize', 26, 'FontColor', [0 0.5 0], 'FontWeight', 'bold', ...
                'HorizontalAlignment', 'center', 'Position', [110, 140, 300, 50]);
            
            obj.NextTrialButton = uibutton(obj.TaskPanel, 'Text', 'Next Trial', ...
                'FontSize', 15, 'Position', [180, 70, 160, 45], ...
                'ButtonPushedFcn', @(src,event) obj.setupTrial());
            
            obj.disableTask();
        end
        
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
        
        function startBlock(obj)
            obj.OutcomeLabel.Text = '';
            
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
        
        function setupTrial(obj)
            obj.IsWaitingForNext = false;
            obj.TrialCount = obj.TrialCount + 1;
            obj.OutcomeLabel.Text = '';
            
            if obj.CurrentPhase == 2 && obj.cb_DropIn.Value
                if isempty(obj.RevalQueue)
                    obj.StateLabel.Text = 'Revaluation Complete';
                    obj.SubStateLabel.Text = 'Ready for sleep / rest recording.';
                    obj.disableTask();
                    return;
                end
                
                targetOutcome = obj.RevalQueue{1};
                obj.RevalQueue(1) = [];
                
                obj.CurrentRootIndex = NaN;
                obj.CurrentAction = 'Forced Exposure';
                obj.CurrentOutcome = targetOutcome;
                
                obj.StateLabel.Text = 'DROP-IN STATE';
                obj.StateLabel.FontColor = [0.2 0.2 0.2];
                obj.SubStateLabel.Text = ['Directly placed into: ' targetOutcome];
                
                obj.LeftButton.Visible = 'off';
                obj.RightButton.Visible = 'off';
                obj.NextTrialButton.Visible = 'off';
                
                reward = obj.getOutcomeReward(targetOutcome);
                pause(0.3);
                obj.deliverReward(reward);
                return;
            end
            
            p = obj.StateProbs;
            if obj.CurrentPhase == 1
                p = ones(1, obj.NumRoots) / obj.NumRoots; % Uniform in baseline
            end
            
            r = rand();
            cumP = cumsum(p);
            obj.CurrentRootIndex = find(r <= cumP, 1, 'first');
            
            rootName = obj.RootNames{obj.CurrentRootIndex};
            obj.StateLabel.Text = rootName;
            obj.StateLabel.FontColor = obj.RootColors(obj.CurrentRootIndex, :);
            obj.SubStateLabel.Text = 'Choose an action to proceed';
            
            obj.LeftButton.Visible = 'on';
            obj.LeftButton.Enable = 'on';
            obj.RightButton.Visible = 'on';
            obj.RightButton.Enable = 'on';
            obj.NextTrialButton.Visible = 'off';
            obj.IsWaitingForChoice = true;
        end
        
        function makeChoice(obj, choice)
            obj.IsWaitingForChoice = false;
            obj.LeftButton.Enable = 'off';
            obj.RightButton.Enable = 'off';
            obj.CurrentAction = choice;
            
            rootChar = obj.RootNames{obj.CurrentRootIndex}(end);
            obj.CurrentOutcome = sprintf('Out_%s_%s', rootChar, choice);
            
            obj.SubStateLabel.Text = ['Transitioning to: ' obj.CurrentOutcome];
            reward = obj.getOutcomeReward(obj.CurrentOutcome);
            
            pause(0.2);
            obj.deliverReward(reward);
        end
        
        function reward = getOutcomeReward(obj, outcome)
            if obj.CurrentPhase == 1 || obj.CurrentPhase == 3
                reward = obj.P1_Rewards(outcome);
            else
                reward = obj.P2_Rewards(outcome);
            end
        end
        
        function deliverReward(obj, reward)
            if obj.cb_Stochastic.Value
                p = obj.StochasticSpinner.Value / 100;
                if rand() > p
                    obj.CurrentReward = 0;
                else
                    obj.CurrentReward = reward;
                end
            else
                obj.CurrentReward = reward;
            end
            
            obj.OutcomeLabel.Text = sprintf('Reward: %d', obj.CurrentReward);
            obj.NextTrialButton.Visible = 'on';
            obj.IsWaitingForNext = true;
            
            if isnan(obj.CurrentRootIndex)
                rName = 'Direct Drop-in';
            else
                rName = obj.RootNames{obj.CurrentRootIndex};
            end
            
            newRow = {obj.TrialCount, obj.CurrentPhase, rName, obj.CurrentAction, obj.CurrentOutcome, obj.CurrentReward};
            obj.DataLog = [obj.DataLog; newRow];
        end
        
        function disableTask(obj)
            obj.LeftButton.Visible = 'off';
            obj.RightButton.Visible = 'off';
            obj.NextTrialButton.Visible = 'off';
            obj.IsWaitingForChoice = false;
            obj.IsWaitingForNext = false;
        end
        
        function exportData(obj)
            if isempty(obj.DataLog)
                uialert(obj.UIFigure, 'No data collected yet.', 'Export Notice');
                return;
            end
            
            T = cell2table(obj.DataLog, 'VariableNames', ...
                {'Trial', 'Phase', 'RootState', 'Action', 'OutcomeState', 'Reward'});
            assignin('base', 'PilotData', T);
            uialert(obj.UIFigure, 'Saved to MATLAB Workspace as variable "PilotData".', 'Export Success');
        end
    end
end