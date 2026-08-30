function FitDynaReplay(PilotData)
    % FITDYNAREPLAY - Fits a Dyna-Q RL model to behavioral data to test 6 replay hypotheses.
    % Based on the EVB framework (Mattar & Daw, 2018) and Roscow et al. (2025).

    if nargin < 1
        % Try to pull PilotData from base workspace if not passed directly
        try
            PilotData = evalin('base', 'PilotData');
        catch
            error('PilotData not found. Run the DynaReplayTask GUI and export data first.');
        end
    end

    % 1. Extract Unique States and Initialization
    Roots = unique(PilotData.RootState(PilotData.Phase == 1));
    Actions = {'Left', 'Right'};
    
    % Define the 6 theoretical offline replay policies
    Policies = {'Random', 'AbsRPE', 'Reward', 'Need', 'Gain', 'EVB'};
    Results = table('Size', [length(Policies), 4], ...
                    'VariableTypes', {'string', 'double', 'double', 'double'}, ...
                    'VariableNames', {'Replay_Policy', 'Alpha', 'Beta', 'NLL'});
                
    num_replays = 10; % Fixed computational budget for offline sleep phase

    fprintf('\n=== Aligning Human Behavior with Dyna Replay ===\n');
    fprintf('Fitting %d trials of behavioral data...\n', height(PilotData));
    
    % 2. Optimization Loop for Each Policy
    for i = 1:length(Policies)
        policy = Policies{i};
        
        % Objective function wrapper to optimize Alpha and Beta
        % p(1) unconstrained -> alpha in [0, 1]
        % p(2) unconstrained -> beta in [0, Inf]
        obj_func = @(p) simulate_dyna(PilotData, Roots, Actions, ...
            1 / (1 + exp(-p(1))), exp(p(2)), policy, num_replays);
        
        % Initial guess: Alpha ~ 0.5, Beta ~ 2.0
        initial_guess = [0, log(2)]; 
        
        % Optimize using Nelder-Mead simplex
        options = optimset('Display', 'off', 'MaxIter', 1000);
        [best_p, min_nll] = fminsearch(obj_func, initial_guess, options);
        
        % Store optimized parameters
        opt_alpha = 1 / (1 + exp(-best_p(1)));
        opt_beta = exp(best_p(2));
        
        Results.Replay_Policy(i) = policy;
        Results.Alpha(i) = opt_alpha;
        Results.Beta(i) = opt_beta;
        Results.NLL(i) = min_nll;
        
        fprintf('Fitted Model [%-8s] | Alpha: %.3f | Beta: %5.2f | NLL: %.3f\n', ...
            policy, opt_alpha, opt_beta, min_nll);
    end
    
    % 3. Evaluate Winning Model
    [~, best_idx] = min(Results.NLL);
    winning_policy = Results.Replay_Policy(best_idx);
    
    fprintf('\n------------------------------------------------------\n');
    fprintf('WINNING MODEL: %s\n', winning_policy);
    fprintf('This means your Phase 3 choices are best explained by an\n');
    fprintf('offline simulation prioritizing %s.\n', winning_policy);
    fprintf('------------------------------------------------------\n\n');
    
    assignin('base', 'DynaFitResults', Results);
end

%% CORE DYNA ENGINE
function nll = simulate_dyna(Data, Roots, Actions, alpha, beta, policy, num_replays)
    % Initialize Q-values and Terminal Values
    Q = dictionary();
    V_term = dictionary();
    Need_Count = dictionary();
    
    for r = 1:length(Roots)
        Need_Count(Roots{r}) = 0;
        for a = 1:length(Actions)
            state_act = sprintf('%s_%s', Roots{r}, Actions{a});
            Q(state_act) = 5; % Optimistic initialization
        end
    end
    
    % Track empirical transition model T(s,a) -> s'
    Transition_Map = dictionary(); 
    
    nll = 0;
    
    % --- ONLINE LEARNING (PHASE 1 & 2) ---
    for t = 1:height(Data)
        phase = Data.Phase(t);
        action = string(Data.Action{t});
        reward = Data.Reward(t);
        outcome = string(Data.OutcomeState{t});
        root = string(Data.RootState{t});
        
        % Update terminal outcome value directly upon observation
        if ~isKey(V_term, outcome)
            V_term(outcome) = reward;
        else
            V_term(outcome) = V_term(outcome) + alpha * (reward - V_term(outcome));
        end
        
        if phase == 1 || (phase == 2 && action ~= "Forced Exposure")
            % Free choice trials: Update Model-Free Q-values online
            state_act = sprintf('%s_%s', root, action);
            
            % Compute choice probability for NLL
            if phase == 1
                q_L = Q(sprintf('%s_Left', root));
                q_R = Q(sprintf('%s_Right', root));
                p_L = exp(beta * q_L) / (exp(beta * q_L) + exp(beta * q_R));
                if action == "Left", nll = nll - log(p_L + 1e-8);
                else, nll = nll - log(1 - p_L + 1e-8); end
            end
            
            % Bellman Update
            delta = V_term(outcome) - Q(state_act);
            Q(state_act) = Q(state_act) + alpha * delta;
            
            % Cache Transition
            Transition_Map(state_act) = outcome;
            
            % Accumulate Need (Empirical Occupancy)
            Need_Count(root) = Need_Count(root) + 1;
            
        elseif phase == 2 && action == "Forced Exposure"
            % TRAPPED ERROR:
            % Subject sees the outcome and reward, updating V_term(outcome).
            % But because they didn't navigate from the root, Q(root, action) 
            % remains stubbornly un-updated, preserving Gain for offline replay.
        end
    end
    
    % Calculate Empirical Need Probabilities (mu)
    total_visits = sum(Need_Count.values);
    Need_Prob = dictionary();
    for r = 1:length(Roots)
        if total_visits > 0
            Need_Prob(Roots{r}) = Need_Count(Roots{r}) / total_visits;
        else
            Need_Prob(Roots{r}) = 1 / length(Roots);
        end
    end
    
    % --- OFFLINE DYNA REPLAY (BETWEEN PHASE 2 & 3) ---
    candidate_transitions = keys(Transition_Map);
    
    for rep = 1:num_replays
        priorities = zeros(length(candidate_transitions), 1);
        
        % Calculate priority for every cached transition
        for c = 1:length(candidate_transitions)
            sa = candidate_transitions(c);
            parts = split(sa, '_');
            root = strjoin(parts(1:end-1), '_'); % Reconstruct Root string
            act = parts(end);
            
            out = Transition_Map(sa);
            v_out = V_term(out);
            
            % Compute TD Error of simulating this branch
            delta = v_out - Q(sa);
            
            % Compute Gain (Mattar & Daw 2018 Formula)
            Q_next_sa = Q(sa) + alpha * delta;
            
            other_act = "Right"; if act == "Right", other_act = "Left"; end
            other_sa = sprintf('%s_%s', root, other_act);
            Q_other = Q(other_sa);
            
            % Identify best action under CURRENT policy
            if Q(sa) >= Q_other, a_old_best = act; else, a_old_best = other_act; end
            
            % Value if we keep old policy after backup
            if a_old_best == act, V_old = Q_next_sa; else, V_old = Q_other; end
            
            % Value if we adopt the newly revealed optimal policy
            V_new = max(Q_next_sa, Q_other);
            
            Gain = V_new - V_old;
            Need = Need_Prob(root);
            
            % Assign Replay Priority based on the tested theoretical model
            switch policy
                case 'Random'
                    priorities(c) = rand();
                case 'AbsRPE'
                    priorities(c) = abs(delta);
                case 'Reward'
                    priorities(c) = v_out;
                case 'Need'
                    priorities(c) = Need;
                case 'Gain'
                    priorities(c) = Gain;
                case 'EVB'
                    priorities(c) = Gain * Need;
            end
        end
        
        % Execute Replay Backup for the highest priority transition
        [max_pri, idx] = max(priorities);
        if max_pri > 0 || strcmp(policy, 'Random')
            best_sa = candidate_transitions(idx);
            out = Transition_Map(best_sa);
            
            % Bellman backup
            delta = V_term(out) - Q(best_sa);
            Q(best_sa) = Q(best_sa) + alpha * delta;
        end
    end
    
    % --- PHASE 3 (TEST) BEHAVIORAL PREDICTION ---
    for t = 1:height(Data)
        if Data.Phase(t) == 3
            root = string(Data.RootState{t});
            action = string(Data.Action{t});
            
            q_L = Q(sprintf('%s_Left', root));
            q_R = Q(sprintf('%s_Right', root));
            
            % Softmax choice probability
            p_L = exp(beta * q_L) / (exp(beta * q_L) + exp(beta * q_R));
            
            if action == "Left"
                nll = nll - log(p_L + 1e-8);
            else
                nll = nll - log(1 - p_L + 1e-8);
            end
        end
    end
end